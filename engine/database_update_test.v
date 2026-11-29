module engine

import nspkg.tests.archivefixtures
import nspkg.tests.retrievalfixtures
import nspkg.tests.signaturefixtures
import os

struct RefreshEvents {
mut:
	items []RetrievalEventKind
	owner &Handle = unsafe { nil }
}

fn refresh_event(context voidptr, event RetrievalEvent) {
	mut state := unsafe { &RefreshEvents(context) }
	state.items << event.kind
	if event.kind == .db_retrieve_failed && state.owner != unsafe { nil } {
		state.owner.local_database() or { eprintln(err) }
	}
}

fn refresh_fetch(context voidptr, request FetchRequest) int {
	mut plan := unsafe { &retrievalfixtures.Plan(context) }
	return plan.fetch(request.url, request.directory, request.filename, request.force)
}

fn refresh_archive(description string) []u8 {
	return archivefixtures.tar_bytes([archivefixtures.Entry{ name: 'app-1-1/desc', text: '%DESC%\n${description}\n\n' }])
}

struct LockRemoval {
mut:
	owner &Handle
	plan  &retrievalfixtures.Plan
	fail  bool
}

fn remove_lock_while_fetching(context voidptr, request FetchRequest) int {
	mut state := unsafe { &LockRemoval(context) }
	os.rm(state.owner.lockfile) or {
		eprintln(err)
		return -1
	}
	if state.fail { return -1 }
	return state.plan.fetch(request.url, request.directory, request.filename, request.force)
}

fn test_refresh_lock_housekeeping_preserves_success_and_primary_failure() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-refresh-missing-lock-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	mut db := handle.register_syncdb('core', 0)!
	db.add_server('custom://repo', false)!
	mut plan := &retrievalfixtures.Plan{
		replies: {
			'custom://repo/core.db': retrievalfixtures.Reply{ status: 0, data: refresh_archive('valid') }
		}
	}
	mut state := &LockRemoval{ owner: handle, plan: plan }
	handle.set_fetch_callback(remove_lock_while_fetching, state)!
	assert handle.update_databases([db], false)!
	assert handle.errno() == .ok
	assert handle.diagnostics.len == 1
	state.fail = true
	if _ := handle.update_databases([db], false) {
		assert false
	}
	assert handle.errno() == .external_download
	assert handle.diagnostics.len == 2
}

fn test_native_database_refresh_cache_invalidation_locking_and_usage() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-db-refresh-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	mut events := &RefreshEvents{ owner: handle }
	handle.set_retrieval_callback(refresh_event, events)!
	mut db := handle.register_syncdb('core', 0)!
	assert events.items == [.database_missing]
	db.add_server('custom://first', false)!
	db.add_server('custom://second', false)!
	mut plan := &retrievalfixtures.Plan{
		replies: {
			'custom://second/core.db': retrievalfixtures.Reply{ status: 0, data: refresh_archive('old') }
		}
	}
	handle.set_fetch_callback(refresh_fetch, plan)!
	events.items.clear()
	old_mask := C.umask(0o077)
	defer { C.umask(old_mask) }
	assert handle.update_databases([db], false)!
	assert events.items == [.db_retrieve_start, .db_retrieve_done]
	assert !os.exists(handle.lockfile)
	assert os.stat(db.path)!.mode & 0o777 == 0o644
	assert os.stat(os.dir(db.path))!.mode & 0o777 == 0o755
	mut original := db.get_pkg('app') or { return error('missing package') }
	assert original.desc == 'old'
	plan.replies['custom://second/core.db'] = retrievalfixtures.Reply{ status: 1 }
	assert !handle.update_databases([db], false)!
	mut current := db.get_pkg('app') or { return error('missing package') }
	assert voidptr(current) != voidptr(original)
	assert current.desc == 'old'
	plan.replies['custom://second/core.db'] = retrievalfixtures.Reply{ status: 0, data: refresh_archive('new') }
	assert handle.update_databases([db], true)!
	assert plan.calls.last().force
	mut replacement := db.get_pkg('app') or { return error('missing package') }
	assert replacement.desc == 'new'
	plan.replies.clear()
	events.items.clear()
	if _ := handle.update_databases([db], false) {
		assert false
	}
	assert handle.errno() == .external_download
	assert events.items == [.db_retrieve_start, .db_retrieve_failed]
	assert voidptr(db.get_pkg('app') or { return error('missing package') }) == voidptr(replacement)
	assert !os.exists(handle.lockfile)
	os.write_file(handle.lockfile, 'foreign')!
	if _ := handle.update_databases([db], false) {
		assert false
	}
	assert handle.errno() == .handle_lock
	assert os.read_file(handle.lockfile)! == 'foreign'
	os.rm(handle.lockfile)!
	plan.replies['custom://second/core.db'] = retrievalfixtures.Reply{ status: 0, data: refresh_archive('locked') }
	handle.start_transaction(transaction_flag_0)!
	assert handle.update_databases([db], true)!
	assert os.exists(handle.lockfile)
	handle.release_transaction()!
	assert !os.exists(handle.lockfile)
	db.set_usage(0)!
	events.items.clear()
	assert handle.update_databases([db], false)!
	assert events.items.len == 0
	if _ := handle.update_databases([], false) {
		assert false
	}
	assert handle.errno() == .wrong_args
}

fn test_native_refresh_signature_validation_and_forced_repair() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-db-refresh-signatures-${os.getpid()}')
	home := os.join_path(dir, 'keys')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	defer { signaturefixtures.cleanup(home) or { eprintln(err) } }
	ring := signaturefixtures.create(home)!
	path := os.join_path(dir, 'source.db')
	os.write_file_array(path, refresh_archive('signed'))!
	ring.sign(path, [ring.fingerprint], false)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	handle.set_string_option(.gpgdir, home)!
	os.write_file_array(os.join_path(dir, 'sync', 'core.db'), refresh_archive('stale'))!
	os.write_file(os.join_path(dir, 'sync', 'core.db.sig'), 'bad signature')!
	mut db := handle.register_syncdb('core', 1024)!
	assert handle.errno() == .db_invalid_sig
	db.add_server('custom://repo', false)!
	mut plan := &retrievalfixtures.Plan{
		replies: {
			'custom://repo/core.db':     retrievalfixtures.Reply{ status: 0, data: os.read_bytes(path)! }
			'custom://repo/core.db.sig': retrievalfixtures.Reply{ status: 0, data: os.read_bytes(path + '.sig')! }
		}
	}
	handle.set_fetch_callback(refresh_fetch, plan)!
	assert handle.update_databases([db], false)!
	assert plan.calls.all(it.force)
	assert db.get_valid()!
	assert db.package_cache()![0].desc == 'signed'
	plan.replies['custom://repo/core.db.sig'] = retrievalfixtures.Reply{ status: 0, data: 'bad signature'.bytes() }
	if _ := handle.update_databases([db], false) {
		assert false
	}
	assert handle.errno() == .db_invalid_sig
	if _ := db.package_cache() {
		assert false
	}
	assert !os.exists(handle.lockfile)
}
