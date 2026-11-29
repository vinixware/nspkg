module engine

import os

$if macos {
	fn C.mkfifo(&char, u16) i32
} $else {
	fn C.mkfifo(&char, u32) i32
}

fn removal_native_package(mut handle Handle, name string, files []string, backups []PackageBackup) !&Package {
	mut db := handle.local_database()!
	mut pkg := Package{ name: name, version: '1-1', origin: .file, groups: ['group'], files: files.map(PackageFile{ name: it }), backup: backups }
	db.prepare_local_package(&pkg)!
	db.write_local_package(mut pkg, true, true)!
	db.invalidate()!
	return db.get_pkg(name) or { return error('missing fixture') }
}

fn removal_native_begin(mut handle Handle, packages []&Package, flags TransactionFlag) ! {
	handle.start_transaction(flags)!
	for pkg in packages { handle.remove_package(pkg)! }
	assert handle.prepare_transaction()!.success
}

fn test_removal_execution_state_and_lock_guards() ! {
	base := os.join_path(os.vtmp_dir(), 'native-remove-state-${os.getpid()}')
	os.mkdir_all(os.join_path(base, 'root'))!
	os.mkdir_all(os.join_path(base, 'db'))!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut handle := initialize(os.join_path(base, 'root'), os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	pkg := removal_native_package(mut handle, 'app', [], [])!
	if _ := handle.commit_transaction() {
		assert false
	}
	assert handle.errno() == .trans_null
	handle.start_transaction(transaction_flag_0)!
	if _ := handle.commit_transaction() {
		assert false
	}
	assert handle.errno() == .trans_not_prepared
	assert handle.prepare_transaction()!.success
	if _ := handle.commit_transaction() {
		assert false
	}
	assert handle.errno() == .trans_not_prepared
	handle.release_transaction()!
	removal_native_begin(mut handle, [pkg], .no_hooks | .no_scriptlet | .nolock)!
	if _ := handle.commit_transaction() {
		assert false
	}
	assert handle.errno() == .trans_not_locked
	handle.release_transaction()!
	removal_native_begin(mut handle, [pkg], .no_hooks | .no_scriptlet)!
	assert handle.unlock_async() == 0
	if _ := handle.commit_transaction() {
		assert false
	}
	assert handle.errno() == .trans_not_locked
	handle.release_transaction()!
}

fn test_removal_failure_and_malformed_paths_keep_database_records() ! {
	base := os.join_path(os.vtmp_dir(), 'native-remove-failure-${os.getpid()}')
	root := os.join_path(base, 'root')
	os.mkdir_all(os.join_path(root, 'etc'))!
	os.mkdir_all(os.join_path(base, 'db'))!
	defer {
		os.chmod(os.join_path(root, 'etc'), 0o755) or { eprintln(err) }
		os.rmdir_all(base) or { eprintln(err) }
	}
	mut handle := initialize(root, os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	file := os.join_path(root, 'etc', 'app')
	os.write_file(file, 'retained')!
	pkg := removal_native_package(mut handle, 'app', ['etc/app'], [])!
	if C.geteuid() != 0 {
		removal_native_begin(mut handle, [pkg], .no_hooks | .no_scriptlet)!
		os.chmod(os.join_path(root, 'etc'), 0o555)!
		if _ := handle.commit_transaction() {
			assert false
		}
		assert handle.errno() == .pkg_cant_remove
		assert os.read_file(file)! == 'retained'
		assert os.is_dir(os.join_path(base, 'db', 'local', 'app-1-1'))
		assert handle.local.get_pkg('app') != none
		handle.release_transaction()!
		os.chmod(os.join_path(root, 'etc'), 0o755)!
	}
	outside := os.join_path(base, 'outside')
	os.write_file(outside, 'outside')!
	bad := removal_native_package(mut handle, 'bad', ['../outside'], [])!
	removal_native_begin(mut handle, [pkg, bad], .no_hooks | .no_scriptlet)!
	defer { handle.release_transaction() or { eprintln(err) } }
	if _ := handle.commit_transaction() {
		assert false
	}
	assert handle.errno() == .pkg_cant_remove
	assert handle.transaction_state()! == .prepared
	assert os.read_file(outside)! == 'outside'
	assert os.read_file(file)! == 'retained'
}

struct InterruptRemoval {
mut:
	handle           &Handle
	events           []CommitEventKind
	release_rejected bool
}

fn interrupt_removal_callback(context voidptr, event CommitEvent) {
	mut state := unsafe { &InterruptRemoval(context) }
	state.events << event.kind
	if event.kind == .package_remove_start {
		state.handle.release_transaction() or { state.release_rejected = err.code() == int(Errno.trans_not_null) }
		assert state.handle.interrupt_transaction_async() == 0
	}
}

fn test_removal_interruption_finishes_current_package_and_retains_the_next() ! {
	base := os.join_path(os.vtmp_dir(), 'native-remove-interrupt-${os.getpid()}')
	root := os.join_path(base, 'root')
	os.mkdir_all(root)!
	os.mkdir_all(os.join_path(base, 'db'))!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut handle := initialize(root, os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	os.write_file(os.join_path(root, 'a'), 'a')!
	os.write_file(os.join_path(root, 'b'), 'b')!
	a := removal_native_package(mut handle, 'a', ['a'], [])!
	b := removal_native_package(mut handle, 'b', ['b'], [])!
	mut db := handle.local_database()!
	assert db.group_cache()![0].packages.len == 2
	mut state := &InterruptRemoval{ handle: handle }
	handle.set_commit_callback(interrupt_removal_callback, state)!
	removal_native_begin(mut handle, [a, b], .no_hooks | .no_scriptlet)!
	defer { handle.release_transaction() or { eprintln(err) } }
	first := handle.transaction_remove()![0].name
	remaining := if first == 'a' { 'b' } else { 'a' }
	handle.commit_transaction()!
	assert state.release_rejected
	assert state.events == [CommitEventKind.transaction_start, .package_remove_start,
		.package_remove_done]
	assert handle.transaction_state()! == .committed
	assert !os.exists(os.join_path(root, first))
	assert os.read_file(os.join_path(root, remaining))! == remaining
	assert db.get_pkg(first) == none
	assert db.get_pkg(remaining) != none
	assert db.group_cache()![0].packages.map(it.name) == [remaining]
}

fn test_malformed_hooks_fail_before_mutating_files() ! {
	base := os.join_path(os.vtmp_dir(), 'native-remove-extensions-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	root := os.join_path(base, 'root')
	dbpath := os.join_path(base, 'db')
	os.mkdir_all(root)!
	os.mkdir_all(dbpath)!
	mut handle := initialize(root, dbpath)!
	defer { handle.release() or { eprintln(err) } }
	pkg := removal_native_package(mut handle, 'app', ['payload'], [])!
	os.write_file(os.join_path(root, 'payload'), 'payload')!
	path := os.join_path(root, 'usr', 'share', 'libalpm', 'hooks')
	os.mkdir_all(path)!
	os.write_file(os.join_path(path, 'test.hook'), 'invalid hook')!
	removal_native_begin(mut handle, [pkg], transaction_flag_0)!
	defer { handle.release_transaction() or { eprintln(err) } }
	if _ := handle.commit_transaction() {
		assert false
	}
	assert handle.errno() == .trans_hook_failed
	assert handle.transaction_state()! == .prepared
	assert os.read_file(os.join_path(root, 'payload'))! == 'payload'
}

fn test_missing_backup_hash_is_preserved_and_rotation_overflow_never_loops() ! {
	base := os.join_path(os.vtmp_dir(), 'native-remove-backup-limit-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for overflow in [false, true] {
		root := os.join_path(base, overflow.str(), 'root')
		dbpath := os.join_path(base, overflow.str(), 'db')
		os.mkdir_all(root)!
		os.mkdir_all(dbpath)!
		mut handle := initialize(root, dbpath)!
		defer { handle.release() or { eprintln(err) } }
		os.write_file(os.join_path(root, 'config'), 'modified')!
		pkg := removal_native_package(mut handle, 'app', ['config'], [PackageBackup{ name: 'config', hash: '(null)', has_hash: true }])!
		if !overflow {
			os.write_file(os.join_path(dbpath, 'local', 'app-1-1', 'files'), '%FILES%\nconfig\n\n%BACKUP%\nconfig\n\n')!
		}
		if overflow {
			os.write_file(os.join_path(root, 'config.pacsave.18446744073709551615'), 'old')!
		}
		removal_native_begin(mut handle, [pkg], .no_hooks | .no_scriptlet)!
		if overflow {
			if _ := handle.commit_transaction() {
				assert false
			}
			assert handle.errno() == .pkg_cant_remove
			assert os.read_file(os.join_path(root, 'config'))! == 'modified'
			assert handle.local.get_pkg('app') != none
		} else {
			handle.commit_transaction()!
			assert os.read_file(os.join_path(root, 'config.pacsave'))! == 'modified'
		}
		handle.release_transaction()!
	}
}

fn test_special_or_unreadable_backup_never_blocks_or_discards_the_record() ! {
	base := os.join_path(os.vtmp_dir(), 'native-remove-unreadable-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for special in [true, false] {
		if !special && C.geteuid() == 0 { continue }
		root := os.join_path(base, special.str(), 'root')
		dbpath := os.join_path(base, special.str(), 'db')
		os.mkdir_all(root)!
		os.mkdir_all(dbpath)!
		mut handle := initialize(root, dbpath)!
		defer { handle.release() or { eprintln(err) } }
		path := os.join_path(root, 'config')
		if special {
			assert C.mkfifo(unsafe { &char(path.str) }, 0o600) == 0
		} else {
			os.write_file(path, 'unreadable')!
			os.chmod(path, 0o000)!
		}
		pkg := removal_native_package(mut handle, 'app', ['config'], [PackageBackup{ name: 'config', hash: 'stored', has_hash: true }])!
		removal_native_begin(mut handle, [pkg], .no_hooks | .no_scriptlet)!
		if _ := handle.commit_transaction() {
			assert false
		}
		assert handle.errno() == .pkg_cant_remove
		assert os.exists(path)
		assert handle.local.get_pkg('app') != none
		handle.release_transaction()!
	}
}
