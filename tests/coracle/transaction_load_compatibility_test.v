module coracle

import nspkg.engine
import nspkg.tests.transactionfixtures
import nspkg.tests.signaturefixtures
import encoding.base64
import os

struct TransactionLoadTrace {
	base           string
	remove_corrupt bool
mut:
	handle &Handle = unsafe { nil }
	items  []string
}

fn reference_transaction_load_event(context voidptr, event &Event) {
	mut trace := unsafe { &TransactionLoadTrace(context) }
	match unsafe { event.type_ } {
		.keyring_start { trace.items << 'keyring:start' }
		.keyring_done { trace.items << 'keyring:done' }
		.key_download_start { trace.items << 'keys:start' }
		.key_download_done { trace.items << 'keys:done' }
		.integrity_start { trace.items << 'integrity:start' }
		.integrity_done { trace.items << 'integrity:done' }
		.load_start { trace.items << 'load:start' }
		.load_done { trace.items << 'load:done' }
		.pkg_retrieve_start {
			trace.items << 'retrieve:start:${unsafe { event.pkg_retrieve.num }}:${unsafe { event.pkg_retrieve.total_size }}'
		}
		.pkg_retrieve_done { trace.items << 'retrieve:done' }
		.pkg_retrieve_failed { trace.items << 'retrieve:failed' }
		.transaction_start { trace.handle.trans_interrupt() or { assert false, err.msg() } }
		else {}
	}
}

fn native_transaction_load_event(context voidptr, event engine.CommitEvent) {
	mut trace := unsafe { &TransactionLoadTrace(context) }
	match event.kind {
		.keyring_start { trace.items << 'keyring:start' }
		.keyring_done { trace.items << 'keyring:done' }
		.key_download_start { trace.items << 'keys:start' }
		.key_download_done { trace.items << 'keys:done' }
		.integrity_start { trace.items << 'integrity:start' }
		.integrity_done { trace.items << 'integrity:done' }
		.load_start { trace.items << 'load:start' }
		.load_done { trace.items << 'load:done' }
		else {}
	}
}

fn native_transaction_load_retrieval(context voidptr, event engine.RetrievalEvent) {
	mut trace := unsafe { &TransactionLoadTrace(context) }
	match event.kind {
		.pkg_retrieve_start {
			trace.items << 'retrieve:start:${event.packages}:${event.total_size}'
		}
		.pkg_retrieve_done { trace.items << 'retrieve:done' }
		.pkg_retrieve_failed { trace.items << 'retrieve:failed' }
		else {}
	}
}

fn reference_transaction_load_progress(context voidptr, kind Progress, name &u8, percent i32, total uint, current uint) {
	phase := match kind {
		.keyring_start { 'keyring' }
		.integrity_start { 'integrity' }
		.load_start { 'load' }
		else { return }
	}
	assert unsafe { cstring_to_vstring(name) } == ''
	mut trace := unsafe { &TransactionLoadTrace(context) }
	trace.items << '${phase}:progress:${percent}:${total}:${current}'
}

fn native_transaction_load_progress(context voidptr, event engine.CommitProgress) {
	if event.kind !in [.keyring, .integrity, .load] { return }
	mut trace := unsafe { &TransactionLoadTrace(context) }
	trace.items << '${event.kind}:progress:${event.percent}:${event.total}:${event.current}'
}

fn reference_transaction_load_question(context voidptr, question &Question) {
	mut trace := unsafe { &TransactionLoadTrace(context) }
	if unsafe { question.type_ } == .import_key {
		value := unsafe { question.import_key }
		trace.items << 'import:' + unsafe { cstring_to_vstring(value.uid) } + ':' + unsafe { cstring_to_vstring(value.fingerprint) }
		mut answer := unsafe { &QuestionAny(question) }
		answer.answer = 0
		return
	}
	assert unsafe { question.type_ } == .corrupted_pkg
	value := unsafe { question.corrupted }
	path := unsafe { cstring_to_vstring(value.filepath) }.replace(trace.base, 'BASE')
	trace.items << 'corrupted:${path}:${value.reason}'
	mut answer := unsafe { &QuestionAny(question) }
	answer.answer = i32(trace.remove_corrupt)
}

fn native_transaction_load_corrupt(context voidptr, path string, reason engine.Errno) bool {
	mut trace := unsafe { &TransactionLoadTrace(context) }
	trace.items << 'corrupted:${path.replace(trace.base, 'BASE')}:${reason}'
	return trace.remove_corrupt
}

struct TransactionLoadObservation {
	success bool
	kind    int
	items   []string
	targets []string
	invalid []string
	cache   map[string]string
}

fn transaction_cache_snapshot(directory string) !map[string]string {
	mut result := map[string]string{}
	for name in os.ls(directory)! {
		result[name] = compute_sha256sum(os.join_path(directory, name)) or { return error('cannot hash cache entry') }
	}
	return result
}

fn reference_load_observation(fixture transactionfixtures.Fixture, scenario string, download_only bool, remove_corrupt bool, level u32, home string) !TransactionLoadObservation {
	handle := initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	handle.option_add_cachedir(fixture.cache)!
	handle.option_set_checkspace(1)!
	if home != '' { handle.option_set_gpgdir(home)! }
	db := handle.register_syncdb('core', int(level))!
	for server in transactionfixtures.servers(fixture, scenario) { db.add_server(server)! }
	if scenario == 'cache-server' { db.add_cache_server('file://' + fixture.server)! }
	mut trace := &TransactionLoadTrace{ base: fixture.base, remove_corrupt: remove_corrupt, handle: handle }
	handle.option_set_eventcb(reference_transaction_load_event, trace)!
	handle.option_set_progresscb(reference_transaction_load_progress, trace)!
	handle.option_set_questioncb(reference_transaction_load_question, trace)!
	mut flags := TransFlag.no_deps | .no_conflicts | .no_hooks | .no_scriptlet
	if download_only { flags |= .download_only }
	handle.trans_init(flags)!
	defer { handle.trans_release() or { eprintln(err) } }
	for name in fixture.names {
		pkg := if scenario == 'local' || (scenario == 'mixed' && name == 'second') {
			handle.pkg_load(os.join_path(fixture.server, '${name}-2-1.pkg.tar'), 1, 0)!
		} else {
			db.get_pkg(name) or { return error('missing reference sync target') }
		}
		handle.add_pkg(pkg)!
	}
	handle.trans_prepare()!.free()
	mut data := &List(unsafe { nil })
	status := C.oracle_alpm_trans_commit(handle, &data)
	kind := if status == 0 { 0 } else { int(handle.errno()) }
	invalid := data.strs().map(it.clone())
	data.free_inner(C.free)
	data.free()
	mut targets := []string{}
	mut added := handle.trans_get_add()
	for pkg in added.pkgs() {
		targets << '${pkg.get_name()}:${pkg.get_version()}:${int(pkg.get_origin())}:${int(pkg.get_reason())}:${int(pkg.get_validation())}:${pkg.get_filename().replace(fixture.base, 'BASE')}:${pkg.get_files().count}'
	}
	assert os.read_file(os.join_path(fixture.root, 'old-payload'))! == 'old'
	assert !os.exists(os.join_path(fixture.root, 'usr'))
	return TransactionLoadObservation{ success: status == 0, kind: kind, items: trace.items.clone(), targets: targets, invalid: invalid, cache: transaction_cache_snapshot(fixture.cache)! }
}

fn native_load_observation(fixture transactionfixtures.Fixture, scenario string, download_only bool, remove_corrupt bool, level u32, home string) !TransactionLoadObservation {
	mut handle := engine.initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	handle.add_string_list(.cache_dirs, fixture.cache)!
	handle.set_integer_option(.check_space, 1)!
	if home != '' { handle.set_string_option(.gpgdir, home)! }
	mut db := handle.register_syncdb('core', level)!
	for server in transactionfixtures.servers(fixture, scenario) { db.add_server(server, false)! }
	if scenario == 'cache-server' { db.add_server('file://' + fixture.server, true)! }
	mut trace := &TransactionLoadTrace{ base: fixture.base, remove_corrupt: remove_corrupt }
	handle.set_commit_callback(native_transaction_load_event, trace)!
	handle.set_commit_progress_callback(native_transaction_load_progress, trace)!
	handle.set_retrieval_callback(native_transaction_load_retrieval, trace)!
	handle.set_transaction_questions(engine.TransactionQuestions{ context: trace, corrupted_package: native_transaction_load_corrupt })!
	handle.set_signature_questions(engine.SignatureQuestions{ context: trace, import_key: native_transaction_load_import })!
	mut flags := engine.TransactionFlag.no_deps | .no_conflicts | .no_hooks | .no_scriptlet
	if download_only { flags |= .download_only }
	handle.start_transaction(flags)!
	defer { handle.release_transaction() or { eprintln(err) } }
	for name in fixture.names {
		pkg := if scenario == 'local' || (scenario == 'mixed' && name == 'second') {
			handle.load_package(os.join_path(fixture.server, '${name}-2-1.pkg.tar'), true, 0)!
		} else {
			db.get_pkg(name) or { return error('missing native sync target') }
		}
		handle.add_package(pkg)!
	}
	assert handle.prepare_transaction()!.success
	result := handle.load_transaction_packages() or { engine.TransactionLoadResult{ kind: unsafe { engine.Errno(err.code()) } } }
	mut targets := []string{}
	for pkg in handle.transaction_add()! {
		targets << '${pkg.name}:${pkg.version}:${int(pkg.origin)}:${int(pkg.reason)}:${pkg.validation}:${pkg.filename.replace(fixture.base, 'BASE')}:${pkg.files.len}'
	}
	assert handle.transaction_state()! == .downloading
	assert os.read_file(os.join_path(fixture.root, 'old-payload'))! == 'old'
	assert !os.exists(os.join_path(fixture.root, 'usr'))
	return TransactionLoadObservation{ success: result.success, kind: int(result.kind), items: trace.items.clone(), targets: targets, invalid: handle.transaction_invalid_packages()!, cache: transaction_cache_snapshot(fixture.cache)! }
}

fn test_native_transaction_loading_matches_libalpm() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-transaction-load-parity-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for scenario in ['cached', 'fetch', 'partial', 'cache-server', 'fallback', 'local', 'mixed',
		'multiple', 'bad-checksum', 'missing-package', 'no-server', 'metadata-name', 'metadata-version',
		'metadata-size', 'metadata-depends', 'metadata-provides', 'metadata-conflicts',
		'metadata-replaces', 'metadata-groups', 'metadata-order', 'metadata-duplicate',
		'invalid-archive', 'missing-checksum'] {
		for download_only in [false, true] {
			for remove_corrupt in [false, true] {
				name := '${scenario}-${download_only}-${remove_corrupt}'
				old_fixture := transactionfixtures.create(os.join_path(base, name, 'old'), scenario)!
				native_fixture := transactionfixtures.create(os.join_path(base, name, 'native'), scenario)!
				expected := reference_load_observation(old_fixture, scenario, download_only, remove_corrupt, 0, '')!
				actual := native_load_observation(native_fixture, scenario, download_only, remove_corrupt, 0, '')!
				assert actual == expected, '${name}: ${actual} != ${expected}'
			}
		}
	}
}

fn native_transaction_load_import(context voidptr, uid string, fingerprint string) bool {
	mut trace := unsafe { &TransactionLoadTrace(context) }
	trace.items << 'import:${uid}:${fingerprint}'
	return false
}

fn test_signed_transaction_loading_and_key_questions_match_libalpm() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-signed-transaction-load-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	signer := signaturefixtures.create(os.join_path(base, 'signer'))!
	defer { signaturefixtures.cleanup(signer.path) or { eprintln(err) } }
	unknown := signaturefixtures.create(os.join_path(base, 'unknown'))!
	defer { signaturefixtures.cleanup(unknown.path) or { eprintln(err) } }
	native_ring := signaturefixtures.empty(os.join_path(base, 'native-ring'))!
	defer { signaturefixtures.cleanup(native_ring.path) or { eprintln(err) } }
	public_key := os.join_path(base, 'known.pub')
	signer.gpg(['--output', public_key, '--export', signer.fingerprint])!
	os.cp(public_key, os.join_path(signer.path, 'pubring.gpg'))!
	native_ring.gpg(['--import', public_key])!
	native_ring.trust(signer.fingerprint, 6)!
	for scenario in ['detached', 'embedded', 'embedded-bad-checksum', 'detached-bad-checksum',
		'tampered', 'tampered-embedded', 'optional-missing', 'required-missing', 'unknown'] {
		for download_only in [false, true] {
			for remove_corrupt in [false, true] {
				name := '${scenario}-${download_only}-${remove_corrupt}'
				old := transactionfixtures.create(os.join_path(base, name, 'old'), 'cached')!
				native := transactionfixtures.create(os.join_path(base, name, 'native'), 'cached')!
				archive := os.join_path(old.server, 'app-2-1.pkg.tar')
				mut extra := ''
				if scenario !in ['optional-missing', 'required-missing'] {
					ring := if scenario == 'unknown' { unknown } else { signer }
					ring.sign(archive, [ring.fingerprint], false)!
					for fixture in [old, native] {
						os.cp(archive + '.sig', os.join_path(fixture.cache, 'app-2-1.pkg.tar.sig'))!
					}
					if scenario.contains('embedded') {
						extra += '%PGPSIG%\n' + base64.encode(os.read_bytes(archive + '.sig')!) + '\n\n'
					}
				}
				if scenario.starts_with('tampered') {
					for fixture in [old, native] {
						path := os.join_path(fixture.cache, 'app-2-1.pkg.tar')
						os.write_file(path, os.read_file(path)!.replace('binary', 'tamper'))!
					}
					hash := compute_sha256sum(os.join_path(old.cache, 'app-2-1.pkg.tar')) or { return error('cannot hash tampered fixture') }
					extra += '%SHA256SUM%\n${hash}\n\n'
				}
				if scenario.ends_with('bad-checksum') {
					extra += '%SHA256SUM%\n' + '0'.repeat(64) + '\n\n'
				}
				transactionfixtures.write_database(old, extra)!
				transactionfixtures.write_database(native, extra)!
				level := if scenario == 'optional-missing' { u32(3) } else { u32(1) }
				expected := reference_load_observation(old, 'cached', download_only, remove_corrupt, level, signer.path)!
				actual := native_load_observation(native, 'cached', download_only, remove_corrupt, level, native_ring.path)!
				if scenario == 'unknown' {
					// sync.c fails this prepass without assigning pm_errno; retain a useful native error.
					assert !expected.success && expected.kind == 0
					assert actual.kind == int(engine.Errno.pkg_invalid_sig)
					assert actual == TransactionLoadObservation{ ...expected, kind: actual.kind }, name
				} else {
					assert actual == expected, '${name}: ${actual} != ${expected}'
				}
			}
		}
	}
}
