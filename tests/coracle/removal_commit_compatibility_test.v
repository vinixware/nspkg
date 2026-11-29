module coracle

import nspkg.engine
import os

struct RemovalExecutionTrace {
	root string
mut:
	items            []string
	reference_handle &Handle        = unsafe { nil }
	native_handle    &engine.Handle = unsafe { nil }
	interrupt        bool
}

fn reference_removal_execution_event(context voidptr, event &Event) {
	mut trace := unsafe { &RemovalExecutionTrace(context) }
	match unsafe { event.type_ } {
		.transaction_start { trace.items << 'transaction:start' }
		.transaction_done { trace.items << 'transaction:done' }
		.package_operation_start {
			trace.items << 'remove:start:${unsafe { event.package_operation.oldpkg }.get_name()}'
			if trace.interrupt {
				trace.reference_handle.trans_interrupt() or { assert false, err.msg() }
			}
		}
		.package_operation_done {
			trace.items << 'remove:done:${unsafe { event.package_operation.oldpkg }.get_name()}'
		}
		.pacsave_created {
			path := unsafe { cstring_to_vstring(event.pacsave_created.file) }
			trace.items << 'pacsave:${path[trace.root.len..]}'
		}
		else {}
	}
}

fn native_removal_execution_event(context voidptr, event engine.CommitEvent) {
	mut trace := unsafe { &RemovalExecutionTrace(context) }
	match event.kind {
		.transaction_start { trace.items << 'transaction:start' }
		.transaction_done { trace.items << 'transaction:done' }
		.package_remove_start {
			trace.items << 'remove:start:${event.old_package.name}'
			if trace.interrupt {
				assert trace.native_handle.interrupt_transaction_async() == 0
			}
		}
		.package_remove_done { trace.items << 'remove:done:${event.old_package.name}' }
		.pacsave_created { trace.items << 'pacsave:${event.file[trace.root.len..]}' }
		else {}
	}
}

fn reference_removal_execution_progress(context voidptr, kind Progress, name &u8, percent i32, total uint, current uint) {
	if kind != .remove_start { return }
	mut trace := unsafe { &RemovalExecutionTrace(context) }
	trace.items << 'progress:${unsafe { cstring_to_vstring(name) }}:${percent}:${total}:${current}'
}

fn native_removal_execution_progress(context voidptr, event engine.CommitProgress) {
	mut trace := unsafe { &RemovalExecutionTrace(context) }
	trace.items << 'progress:${event.package}:${event.percent}:${event.total}:${event.current}'
}

fn removal_execution_fixture(base string, scenario string) ! {
	root := os.join_path(base, 'root')
	db := os.join_path(base, 'db', 'local')
	os.mkdir_all(os.join_path(root, 'etc'))!
	os.mkdir_all(os.join_path(root, 'usr', 'bin'))!
	os.mkdir_all(os.join_path(db, 'app-1-1'))!
	os.write_file(os.join_path(db, 'ALPM_DB_VERSION'), '9\n')!
	config := os.join_path(root, 'etc', 'app.conf')
	os.write_file(config, 'original')!
	hash := compute_md5sum(config) or { return error('cannot hash fixture') }
	mut backups := '%BACKUP%\netc/app.conf\t${if scenario == 'empty-hash' { '' } else { hash }}\n\n'
	if scenario == 'no-backup' { backups = '' }
	if scenario in ['modified', 'nosave', 'rotation', 'empty-hash', 'dangling-pacsave', 'cyclic-pacsave'] {
		os.write_file(config, 'modified')!
	}
	if scenario == 'missing' { os.rm(config)! }
	if scenario in ['backup-symlink', 'broken-config', 'cyclic-config'] {
		os.rm(config)!
		target := match scenario {
			'backup-symlink' { 'target' }
			'broken-config' { 'missing' }
			else { 'app.conf' }
		}
		os.symlink(target, config)!
		if scenario == 'backup-symlink' {
			os.write_file(os.join_path(root, 'etc', 'target'), 'modified')!
		}
	}
	os.write_file(os.join_path(root, 'usr', 'bin', 'app'), 'executable')!
	mut files := ['etc/', 'etc/app.conf', 'usr/', 'usr/bin/', 'usr/bin/app']
	if scenario == 'symlink' {
		os.mkdir_all(os.join_path(root, 'target'))!
		os.symlink('target', os.join_path(root, 'link'))!
		files << 'link/'
	}
	if scenario == 'merged' {
		os.mkdir_all(os.join_path(root, 'usr', 'lib'))!
		os.write_file(os.join_path(root, 'usr', 'lib', 'app'), 'library')!
		os.symlink('usr/lib', os.join_path(root, 'lib'))!
		files << ['lib/', 'lib/app']
	}
	if scenario == 'rotation' {
		for suffix in ['.pacsave', '.pacsave.1', '.pacsave.3', '.pacsave.03'] {
			os.write_file(config + suffix, suffix)!
		}
	}
	if scenario == 'dangling-pacsave' { os.symlink('missing', config + '.pacsave')! }
	if scenario == 'cyclic-pacsave' { os.symlink('app.conf.pacsave', config + '.pacsave')! }
	files.sort()
	os.write_file(os.join_path(db, 'app-1-1', 'desc'), '%GROUPS%\ntest\n\n')!
	os.write_file(os.join_path(db, 'app-1-1', 'files'), '%FILES%\n${files.join('\n')}\n\n${backups}')!
	if scenario == 'shared' {
		os.mkdir_all(os.join_path(db, 'keeper-1-1'))!
		os.write_file(os.join_path(db, 'keeper-1-1', 'desc'), '%GROUPS%\ntest\n\n')!
		os.write_file(os.join_path(db, 'keeper-1-1', 'files'), '%FILES%\netc/\n\n')!
	}
	if scenario == 'interrupt' {
		os.write_file(os.join_path(root, 'usr', 'bin', 'later'), 'later')!
		os.mkdir_all(os.join_path(db, 'later-1-1'))!
		os.write_file(os.join_path(db, 'later-1-1', 'desc'), '%GROUPS%\ntest\n\n')!
		os.write_file(os.join_path(db, 'later-1-1', 'files'), '%FILES%\nusr/\nusr/bin/\nusr/bin/later\n\n')!
	}
}

fn removal_tree_snapshot(root string, path string, mut result map[string]string) ! {
	for name in os.ls(path)! {
		full := os.join_path(path, name)
		relative := full[root.len..]
		if os.is_link(full) {
			result[relative] = 'link:' + os.readlink(full)!
		} else if os.is_dir(full) {
			result[relative] = 'dir'
			removal_tree_snapshot(root, full, mut result)!
		} else {
			result[relative] = 'file:' + os.read_file(full)!
		}
	}
}

fn reference_execute_removal(handle &Handle, packages []&Package, flags TransFlag) ! {
	handle.trans_init(flags)!
	defer { handle.trans_release() or { eprintln(err) } }
	for pkg in packages { handle.remove_pkg(pkg)! }
	prepared := handle.trans_prepare()!
	prepared.free()
	committed := handle.trans_commit()!
	committed.free()
}

fn native_execute_removal(mut handle engine.Handle, packages []&engine.Package, flags engine.TransactionFlag) ! {
	handle.start_transaction(flags)!
	defer { handle.release_transaction() or { eprintln(err) } }
	for pkg in packages { handle.remove_package(pkg)! }
	assert handle.prepare_transaction()!.success
	handle.commit_transaction()!
	assert handle.transaction_state()! == .committed
}

fn test_native_removal_commit_files_backups_events_and_progress_match_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-removal-execution-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	for scenario in ['default', 'unchanged', 'modified', 'empty-hash', 'no-backup', 'nosave',
		'noupgrade', 'negated', 'noextract', 'missing', 'shared', 'symlink', 'merged', 'rotation',
		'dangling-pacsave', 'cyclic-pacsave', 'backup-symlink', 'broken-config', 'cyclic-config',
		'db-only', 'interrupt'] {
		base := os.join_path(dir, scenario)
		old_base := os.join_path(base, 'old')
		native_base := os.join_path(base, 'native')
		removal_execution_fixture(old_base, scenario)!
		removal_execution_fixture(native_base, scenario)!
		old := initialize(os.join_path(old_base, 'root'), os.join_path(old_base, 'db'))!
		defer { old.release() or { eprintln(err) } }
		mut native := engine.initialize(os.join_path(native_base, 'root'), os.join_path(native_base, 'db'))!
		defer { native.release() or { eprintln(err) } }
		mut expected := &RemovalExecutionTrace{ root: old.option_get_root(), reference_handle: old, interrupt: scenario == 'interrupt' }
		mut actual := &RemovalExecutionTrace{ root: native.root, native_handle: native, interrupt: scenario == 'interrupt' }
		old.option_set_eventcb(reference_removal_execution_event, expected)!
		old.option_set_progresscb(reference_removal_execution_progress, expected)!
		native.set_commit_callback(native_removal_execution_event, actual)!
		native.set_commit_progress_callback(native_removal_execution_progress, actual)!
		if scenario in ['noupgrade', 'negated'] {
			old.option_add_noupgrade('etc/*')!
			native.add_string_list(.no_upgrade, 'etc/*')!
			if scenario == 'negated' {
				old.option_add_noupgrade('!etc/app.conf')!
				native.add_string_list(.no_upgrade, '!etc/app.conf')!
			}
		}
		if scenario == 'noextract' {
			old.option_add_no_extract('etc/*')!
			native.add_string_list(.no_extract, 'etc/*')!
		}
		old_db := old.get_localdb()!
		mut db := native.local_database()!
		old_pkg := old_db.get_pkg('app') or { return error('missing reference package') }
		pkg := db.get_pkg('app') or { return error('missing native package') }
		mut flags := TransFlag.no_hooks | .no_scriptlet
		if scenario == 'default' { flags = trans_flag_0 }
		if scenario == 'nosave' { flags |= .no_save }
		if scenario == 'db-only' { flags |= .db_only }
		mut old_targets := [old_pkg]
		mut targets := [pkg]
		if scenario == 'interrupt' {
			old_targets << old_db.get_pkg('later') or { return error('missing later package') }
			targets << db.get_pkg('later') or { return error('missing later package') }
			flags |= .no_deps
		}
		reference_execute_removal(old, old_targets, flags)!
		native_execute_removal(mut native, targets, unsafe { engine.TransactionFlag(flags) })!
		assert actual.items == expected.items, '${scenario}: ${actual.items} != ${expected.items}'
		mut expected_files := map[string]string{}
		mut actual_files := map[string]string{}
		removal_tree_snapshot(old_base + '/', old_base, mut expected_files)!
		removal_tree_snapshot(native_base + '/', native_base, mut actual_files)!
		assert actual_files == expected_files, '${scenario}: ${actual_files} != ${expected_files}'
		assert db.get_pkg('app') == none
		assert !os.exists(native.lockfile)
	}
}
