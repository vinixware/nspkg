module engine

import os

fn test_transaction_lock_ownership_and_lifecycle() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-transaction-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut first := initialize('/', dir)!
	defer { first.release() or { eprintln(err) } }
	mut second := initialize('/', dir)!
	defer { second.release() or { eprintln(err) } }
	first.start_transaction(TransactionFlag.zero())!
	assert os.exists(first.lockfile)
	assert os.stat(first.lockfile)!.mode & 0o777 == 0
	assert C.fcntl(first.lockfd, C.F_GETFD) & C.FD_CLOEXEC != 0
	if _ := first.start_transaction(.nolock) {
		assert false
	}
	assert first.errno() == .trans_not_null
	if _ := second.start_transaction(TransactionFlag.zero()) {
		assert false
	}
	assert second.errno() == .handle_lock
	second.unlock()!
	assert os.exists(first.lockfile)
	assert first.prepare_transaction()!.success
	assert first.transaction_state()! == .initialized
	assert first.prepare_transaction()!.success
	if _ := first.release() {
		assert false
	}
	if _ := first.register_syncdb('core', 0) {
		assert false
	}
	assert first.errno() == .trans_not_null
	first.release_transaction()!
	assert !os.exists(first.lockfile)
	if _ := first.release_transaction() {
		assert false
	}
	assert first.errno() == .trans_null
	os.write_file(first.lockfile, 'foreign')!
	first.start_transaction(.nolock)!
	first.unlock()!
	first.release_transaction()!
	assert os.read_file(first.lockfile)! == 'foreign'
}

fn test_transaction_accepts_lock_descriptor_zero() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-transaction-fd-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	saved := C.dup(0)
	C.close(0)
	defer {
		if saved >= 0 {
			assert C.dup2(saved, 0) >= 0
			C.close(saved)
		}
	}
	handle.start_transaction(TransactionFlag.zero())!
	assert handle.lockfd == 0
	handle.release_transaction()!
	assert !os.exists(handle.lockfile)
}

fn test_unlock_and_interrupt_do_not_allocate_error_details() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-transaction-async-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	assert handle.interrupt_transaction_async() == -1
	assert handle.errno() == .trans_null
	handle.start_transaction(TransactionFlag.zero())!
	assert handle.interrupt_transaction_async() == -1
	assert handle.errno() == .trans_type
	handle.transaction.state = .committing
	assert handle.interrupt_transaction_async() == 0
	assert handle.transaction.state == .interrupted
	assert handle.interrupt_transaction_async() == 0
	os.rm(handle.lockfile)!
	handle.fail(.wrong_args, 'stale detail')
	assert handle.unlock_async() == -1
	assert handle.errno() == .system
	assert handle.error().msg() == Errno.system.strerror()
	assert handle.last_detail == 'stale detail'
	assert handle.unlock_async() == 0
	handle.release_transaction()!
	handle.start_transaction(TransactionFlag.zero())!
	os.rm(handle.lockfile)!
	handle.release_transaction()!
	assert handle.diagnostics.len == 1
	assert !handle.transaction_active
	mut absent := unsafe { &Handle(nil) }
	assert absent.errno() == .handle_null
	assert absent.unlock_async() == -1
	assert absent.interrupt_transaction_async() == -1
	if _ := absent.start_transaction(.nolock) {
		assert false
	}
}

fn test_removal_targets_are_snapshots_owned_by_the_transaction() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-removal-snapshot-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'local', 'pkg-1-1'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
	os.write_file(os.join_path(dir, 'local', 'pkg-1-1', 'desc'), '%DESC%\nOriginal\n\n%DEPENDS%\noriginal-dependency\n\n')!
	os.write_file(os.join_path(dir, 'local', 'pkg-1-1', 'files'), '%FILES%\nusr/bin/pkg\n\n')!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	mut db := handle.local_database()!
	mut pkg := db.get_pkg('pkg') or { return error('package missing') }
	handle.start_transaction(.nolock)!
	handle.remove_package(pkg)!
	handle.remove_package(pkg)!
	mut remove := handle.transaction_remove()!
	assert remove.len == 1
	assert voidptr(remove[0]) != voidptr(pkg)
	pkg.desc = 'Changed'
	pkg.depends[0] = dep_from_string('changed-dependency')
	pkg.files[0] = PackageFile{ name: 'changed-file' }
	assert remove[0].desc == 'Original'
	assert remove[0].depends[0].name() == 'original-dependency'
	assert remove[0].files[0].name == 'usr/bin/pkg'
	remove.clear()
	assert handle.transaction_remove()!.len == 1
	assert handle.prepare_transaction()!.success
	assert handle.transaction_state()! == .prepared
	if _ := handle.remove_package(pkg) {
		assert false
	}
	assert handle.errno() == .trans_not_initialized
	if _ := handle.prepare_transaction() {
		assert false
	}
	handle.release_transaction()!
}
