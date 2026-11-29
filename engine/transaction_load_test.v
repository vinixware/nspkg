module engine

import nspkg.tests.transactionfixtures
import nspkg.tests.signaturefixtures
import os

fn test_transaction_dependency_comparison_preserves_multisets_and_ignores_descriptions() {
	first := [dep_from_string('alpha>=1: first'), dep_from_string('beta'),
		dep_from_string('alpha>=1: second')]
	assert transaction_dependency_fields_equal(first, [dep_from_string('alpha>=1'),
		dep_from_string('alpha>=1: changed'), dep_from_string('beta')])
	assert !transaction_dependency_fields_equal(first, [dep_from_string('alpha>=1'),
		dep_from_string('beta'), dep_from_string('beta')])
	assert !transaction_dependency_fields_equal(first, [dep_from_string('alpha>=1'),
		dep_from_string('alpha>1'), dep_from_string('beta')])
	assert !transaction_dependency_fields_equal(first, [dep_from_string('alpha>=1'),
		dep_from_string('alpha>=2'), dep_from_string('beta')])
	assert transaction_dependency_fields_equal([Dependency{}], [dep_from_string('')])
	// The equality check compares fields, including unusual names and versions.
	assert !transaction_dependency_fields_equal([
		dependency_from_fields('ab', 'c', '', .equal, false),
	], [dependency_from_fields('a', 'bc', '', .equal, false)])
	mut large := []Dependency{cap: 2000}
	mut reversed := []Dependency{cap: 2000}
	for index in 0 .. 2000 { large << dep_from_string('package-${index}>=1') }
	for index := large.len - 1; index >= 0; index-- { reversed << large[index] }
	assert transaction_dependency_fields_equal(large, reversed)
}

struct NativeLoadTrace {
mut:
	handle    &Handle
	events    []CommitEventKind
	protected bool
}

fn native_load_trace(context voidptr, event CommitEvent) {
	mut state := unsafe { &NativeLoadTrace(context) }
	state.events << event.kind
	if event.kind == .keyring_start {
		state.handle.release_transaction() or { state.protected = err.code() == int(Errno.trans_not_null) }
		if _ := state.handle.load_transaction_packages() {
			assert false
		}
		assert state.handle.errno() == .trans_not_prepared
		if _ := state.handle.check_file_conflicts() {
			assert false
		}
		assert state.handle.errno() == .trans_not_null
	}
}

fn test_transaction_load_state_ownership_and_native_download_only_commit() ! {
	base := os.join_path(os.vtmp_dir(), 'native-transaction-load-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	fixture := transactionfixtures.create(base, 'fetch')!
	mut handle := initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	handle.add_string_list(.cache_dirs, fixture.cache)!
	mut db := handle.register_syncdb('core', 0)!
	db.add_server('file://' + fixture.server, false)!
	mut pkg := db.get_pkg('app') or { return error('missing sync target') }
	if _ := handle.load_transaction_packages() {
		assert false
	}
	assert handle.errno() == .trans_null
	handle.start_transaction(.no_deps | .no_conflicts | .no_hooks | .no_scriptlet | .download_only)!
	defer { handle.release_transaction() or { eprintln(err) } }
	if _ := handle.load_transaction_packages() {
		assert false
	}
	assert handle.errno() == .trans_not_prepared
	handle.add_package(pkg)!
	assert handle.prepare_transaction()!.success
	mut state := &NativeLoadTrace{ handle: handle }
	handle.set_commit_callback(native_load_trace, state)!
	handle.commit_transaction()!
	assert state.protected
	assert state.events == [CommitEventKind.keyring_start, .keyring_done, .integrity_start,
		.integrity_done]
	assert handle.transaction_state()! == .downloading
	assert handle.transaction_add()![0].origin == .sync_db
	assert pkg.download_bytes == 0
	assert !pkg.download_size_loaded
	assert os.is_file(os.join_path(fixture.cache, 'app-2-1.pkg.tar'))
	assert os.read_file(os.join_path(fixture.root, 'old-payload'))! == 'old'
	assert !os.exists(os.join_path(fixture.root, 'usr'))
}

fn test_transaction_load_transfers_old_snapshot_without_detaching_sync_cache() ! {
	base := os.join_path(os.vtmp_dir(), 'native-transaction-replacement-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	fixture := transactionfixtures.create(base, 'cached')!
	mut handle := initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	handle.add_string_list(.cache_dirs, fixture.cache)!
	mut db := handle.register_syncdb('core', 0)!
	db.add_server('file://' + fixture.server, false)!
	mut pkg := db.get_pkg('app') or { return error('missing sync target') }
	handle.start_transaction(.no_deps | .no_conflicts | .no_hooks | .no_scriptlet)!
	defer { handle.release_transaction() or { eprintln(err) } }
	handle.add_package(pkg)!
	assert handle.prepare_transaction()!.success
	pkg.reason = .depend
	assert pkg.old_package != unsafe { nil }
	result := handle.load_transaction_packages()!
	assert result.success
	loaded := handle.transaction_add()![0]
	assert loaded.origin == .file
	assert loaded.files_loaded
	assert loaded.reason == .depend
	assert loaded.validation == 4
	assert loaded.old_package.name == 'app'
	assert loaded.old_package.version == '1-1'
	assert pkg.old_package == unsafe { nil }
	assert pkg.origin == .sync_db
	assert db.get_pkg('app') or { return error('lost sync cache') } == pkg
	assert handle.check_file_conflicts()!.success
	assert os.read_file(os.join_path(fixture.root, 'old-payload'))! == 'old'
}

fn test_download_space_rounding_cushion_and_overflow() ! {
	assert download_space_needed([i64(0), 4095, 4096], 4096, 10000)! == 506
	assert download_space_needed([], 4096, 100000000)! == 5121
	if _ := download_space_needed([i64(-1)], 4096, 10000) {
		assert false
	}
	if _ := download_space_needed([max_i64, max_i64], 1, 10000) {
		assert false
	}
	if _ := download_space_needed([], 0, 10000) {
		assert false
	}
}

struct TransactionImportState {
	ring        signaturefixtures.Keyring
	public_key  string
	fingerprint string
mut:
	questions []string
}

fn transaction_import_key(context voidptr, uid string, fingerprint string) bool {
	mut state := unsafe { &TransactionImportState(context) }
	state.questions << '${uid}:${fingerprint}'
	state.ring.gpg(['--import', state.public_key]) or { assert false, err.msg() }
	state.ring.trust(state.fingerprint, 6) or { assert false, err.msg() }
	return true
}

fn test_transaction_key_import_is_deduplicated_and_verifies_every_target() ! {
	base := os.join_path(os.vtmp_dir(), 'native-transaction-key-import-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	fixture := transactionfixtures.create(base, 'multiple')!
	signer := signaturefixtures.create(os.join_path(base, 'signer'))!
	defer { signaturefixtures.cleanup(signer.path) or { eprintln(err) } }
	ring := signaturefixtures.empty(os.join_path(base, 'verifier'))!
	defer { signaturefixtures.cleanup(ring.path) or { eprintln(err) } }
	public_key := os.join_path(base, 'signer.pub')
	signer.gpg(['--output', public_key, '--export', signer.fingerprint])!
	for name in fixture.names {
		archive := os.join_path(fixture.cache, '${name}-2-1.pkg.tar')
		signer.sign(archive, [signer.fingerprint], false)!
	}
	mut handle := initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	handle.add_string_list(.cache_dirs, fixture.cache)!
	handle.set_string_option(.gpgdir, ring.path)!
	mut db := handle.register_syncdb('core', 1)!
	db.add_server('file://' + fixture.server, false)!
	mut state := &TransactionImportState{ ring: ring, public_key: public_key, fingerprint: signer.fingerprint }
	handle.set_signature_questions(SignatureQuestions{ context: state, import_key: transaction_import_key })!
	handle.start_transaction(.no_deps | .no_conflicts | .no_hooks | .no_scriptlet)!
	defer { handle.release_transaction() or { eprintln(err) } }
	for name in fixture.names {
		handle.add_package(db.get_pkg(name) or { return error('missing signed target') })!
	}
	assert handle.prepare_transaction()!.success
	assert handle.load_transaction_packages()!.success
	assert state.questions == ['Fixture <fixture@example.invalid>:${signer.fingerprint[signer.fingerprint.len - 16..]}']
	assert handle.transaction_add()!.all(it.validation == 12 && it.origin == .file)
	assert os.read_file(os.join_path(fixture.root, 'old-payload'))! == 'old'
	bad_home := os.join_path(base, 'not-a-keyring')
	os.write_file(bad_home, 'regular file')!
	mut broken := initialize(fixture.root, fixture.db)!
	defer { broken.release() or { eprintln(err) } }
	broken.add_string_list(.cache_dirs, fixture.cache)!
	broken.set_string_option(.gpgdir, bad_home)!
	mut broken_db := broken.register_syncdb('core', 1)!
	broken_db.add_server('file://' + fixture.server, false)!
	broken.start_transaction(.no_deps | .no_conflicts | .no_hooks | .no_scriptlet | .nolock)!
	defer { broken.release_transaction() or { eprintln(err) } }
	broken.add_package(broken_db.get_pkg('app') or { return error('missing broken-keyring target') })!
	assert broken.prepare_transaction()!.success
	mut trace := &NativeLoadTrace{ handle: broken }
	broken.set_commit_callback(native_load_trace, trace)!
	failed := broken.load_transaction_packages() or { TransactionLoadResult{ kind: unsafe { Errno(err.code()) } } }
	assert !failed.success && failed.kind == .pkg_invalid_sig
	assert !broken.execution_active && !broken.transaction.loading_packages
	assert os.read_file(os.join_path(fixture.root, 'old-payload'))! == 'old'
}

struct TransactionErrorTrace {
mut:
	handle &Handle
}

fn clear_transaction_errno(context voidptr, _ CommitEvent) {
	mut state := unsafe { &TransactionErrorTrace(context) }
	state.handle.transaction_add() or { assert false, err.msg() }
}

fn test_transaction_validation_error_survives_callbacks_and_preserves_local_records() ! {
	base := os.join_path(os.vtmp_dir(), 'native-transaction-load-errors-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	fixture := transactionfixtures.create(base, 'bad-checksum')!
	mut handle := initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	handle.add_string_list(.cache_dirs, fixture.cache)!
	mut db := handle.register_syncdb('core', 0)!
	db.add_server('file://' + fixture.server, false)!
	handle.start_transaction(.no_deps | .no_conflicts | .no_hooks | .no_scriptlet | .download_only)!
	defer { handle.release_transaction() or { eprintln(err) } }
	handle.add_package(db.get_pkg('app') or { return error('missing corrupt target') })!
	assert handle.prepare_transaction()!.success
	state := &TransactionErrorTrace{ handle: handle }
	handle.set_commit_callback(clear_transaction_errno, state)!
	if _ := handle.commit_transaction() {
		assert false
	}
	assert handle.errno() == .pkg_invalid_checksum
	assert handle.transaction_state()! == .downloading
	assert !handle.execution_active
	assert !handle.transaction.loading_packages
	assert os.is_dir(os.join_path(fixture.db, 'local', 'app-1-1'))
	assert os.read_file(os.join_path(fixture.root, 'old-payload'))! == 'old'
}
