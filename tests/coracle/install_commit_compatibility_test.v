module coracle

import nspkg.engine
import nspkg.tests.installfixtures
import os

struct InstallExecutionTrace {
	root      string
	interrupt bool
mut:
	items     []string
	reference &Handle        = unsafe { nil }
	native    &engine.Handle = unsafe { nil }
}

fn install_reference_event(context voidptr, event &Event) {
	mut trace := unsafe { &InstallExecutionTrace(context) }
	type_ := unsafe { event.type_ }
	match type_ {
		.package_operation_start, .package_operation_done {
			item := unsafe { event.package_operation }
			old := if item.oldpkg == unsafe { nil } {
				''
			} else {
				item.oldpkg.get_name() + ':' + item.oldpkg.get_version()
			}
			new := if item.newpkg == unsafe { nil } {
				''
			} else {
				item.newpkg.get_name() + ':' + item.newpkg.get_version() + ':' + u32(item.newpkg.get_reason()).str()
			}
			trace.items << '${type_}:${item.operation}:${old}:${new}'
			if trace.interrupt && type_ == .package_operation_start && item.operation != .remove {
				trace.reference.trans_interrupt() or { assert false, err.msg() }
			}
		}
		.pacnew_created {
			item := unsafe { event.pacnew_created }
			trace.items << 'pacnew:${item.from_noupgrade}:${unsafe { cstring_to_vstring(item.file) }[trace.root.len..]}'
		}
		.pacsave_created {
			trace.items << 'pacsave:${unsafe { cstring_to_vstring(event.pacsave_created.file) }[trace.root.len..]}'
		}
		.transaction_start, .transaction_done, .fileconflicts_start, .fileconflicts_done,
		.keyring_start, .keyring_done, .integrity_start, .integrity_done, .load_start, .load_done,
		.diskspace_start, .diskspace_done {
			trace.items << type_.str()
		}
		else {}
	}
}

fn install_native_event(context voidptr, event engine.CommitEvent) {
	mut trace := unsafe { &InstallExecutionTrace(context) }
	match event.kind {
		.package_install_start, .package_install_done, .package_remove_start, .package_remove_done {
			old := if event.old_package == unsafe { nil } {
				''
			} else {
				event.old_package.name + ':' + event.old_package.version
			}
			new := if event.new_package == unsafe { nil } {
				''
			} else {
				event.new_package.name + ':' + event.new_package.version + ':' + u32(event.new_package.reason).str()
			}
			phase := if event.kind in [.package_install_start, .package_remove_start] {
				'package_operation_start'
			} else {
				'package_operation_done'
			}
			trace.items << '${phase}:${event.operation}:${old}:${new}'
			if trace.interrupt && event.kind == .package_install_start {
				assert trace.native.interrupt_transaction_async() == 0
			}
		}
		.pacnew_created {
			trace.items << 'pacnew:${if event.from_no_upgrade { 1 } else { 0 }}:${event.file[trace.root.len..]}'
		}
		.pacsave_created { trace.items << 'pacsave:${event.file[trace.root.len..]}' }
		.file_conflicts_start { trace.items << 'fileconflicts_start' }
		.file_conflicts_done { trace.items << 'fileconflicts_done' }
		else { trace.items << event.kind.str() }
	}
}

fn install_reference_progress(context voidptr, kind Progress, name &u8, percent i32, total uint, current uint) {
	mut trace := unsafe { &InstallExecutionTrace(context) }
	trace.items << 'progress:${kind.str().all_before('_start')}:${unsafe { cstring_to_vstring(name) }}:${percent}:${total}:${current}'
}

fn install_native_progress(context voidptr, item engine.CommitProgress) {
	mut trace := unsafe { &InstallExecutionTrace(context) }
	kind := if item.kind == .file_conflicts { 'conflicts' } else { item.kind.str() }
	trace.items << 'progress:${kind}:${item.package}:${item.percent}:${item.total}:${item.current}'
}

fn install_reference(fixture installfixtures.Fixture, scenario installfixtures.Scenario) ![]string {
	handle := initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	handle.option_add_cachedir(fixture.cache)!
	mut trace := &InstallExecutionTrace{ root: handle.option_get_root(), reference: handle, interrupt: scenario.interrupt }
	handle.option_set_eventcb(install_reference_event, trace)!
	handle.option_set_progresscb(install_reference_progress, trace)!
	for pattern in scenario.no_upgrade { handle.option_add_noupgrade(pattern)! }
	for pattern in scenario.no_extract { handle.option_add_no_extract(pattern)! }
	handle.option_set_checkspace(if scenario.check_space { 1 } else { 0 })!
	mut flags := TransFlag.no_deps | .no_conflicts | .no_hooks | .no_scriptlet
	if scenario.db_only { flags.set(.db_only) }
	if scenario.no_save { flags.set(.no_save) }
	if scenario.all_deps { flags.set(.all_deps) }
	if scenario.all_explicit { flags.set(.all_explicit) }
	handle.trans_init(flags)!
	defer { handle.trans_release() or { eprintln(err) } }
	if scenario.remove_victim {
		db := handle.get_localdb()!
		handle.remove_pkg(db.get_pkg('victim') or { return error('missing victim') })!
	}
	for path in fixture.archives {
		handle.add_pkg(handle.pkg_load(path, if scenario.partial { 0 } else { 1 }, 0)!)!
	}
	handle.trans_prepare()!.free()
	handle.trans_commit()!.free()
	return trace.items.clone()
}

fn install_native(fixture installfixtures.Fixture, scenario installfixtures.Scenario) ![]string {
	mut handle := engine.initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	handle.add_string_list(.cache_dirs, fixture.cache)!
	mut trace := &InstallExecutionTrace{ root: handle.root, native: handle, interrupt: scenario.interrupt }
	handle.set_commit_callback(install_native_event, trace)!
	handle.set_commit_progress_callback(install_native_progress, trace)!
	for pattern in scenario.no_upgrade { handle.add_string_list(.no_upgrade, pattern)! }
	for pattern in scenario.no_extract { handle.add_string_list(.no_extract, pattern)! }
	handle.set_integer_option(.check_space, if scenario.check_space { 1 } else { 0 })!
	mut flags := engine.TransactionFlag.no_deps | .no_conflicts | .no_hooks | .no_scriptlet
	if scenario.db_only { flags.set(.db_only) }
	if scenario.no_save { flags.set(.no_save) }
	if scenario.all_deps { flags.set(.all_deps) }
	if scenario.all_explicit { flags.set(.all_explicit) }
	handle.start_transaction(flags)!
	defer { handle.release_transaction() or { eprintln(err) } }
	if scenario.remove_victim {
		mut db := handle.local_database()!
		handle.remove_package(db.get_pkg('victim') or { return error('missing victim') })!
	}
	for path in fixture.archives {
		handle.add_package(handle.load_package(path, !scenario.partial, 0)!)!
	}
	assert handle.prepare_transaction()!.success
	handle.commit_transaction()!
	assert handle.transaction_state()! == .committed
	mut db := handle.local_database()!
	mut installed := db.get_pkg('app') or { return error('missing installed package') }
	assert installed.version == scenario.version
	assert installed.origin == .local_db
	assert voidptr(installed.owner_database()!) == voidptr(db)
	assert installed.install_date == 1700000000
	return trace.items.clone()
}

fn test_native_install_upgrade_backups_database_and_progress_match_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-install-execution-${os.getpid()}')
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	previous := os.getenv_opt('SOURCE_DATE_EPOCH')
	assert os.setenv('SOURCE_DATE_EPOCH', '1700000000', true) == 0
	defer {
		if value := previous {
			os.setenv('SOURCE_DATE_EPOCH', value, true)
		} else {
			os.unsetenv('SOURCE_DATE_EPOCH')
		}
	}
	mut cases := []installfixtures.Scenario{}
	for local in ['original', 'incoming', 'custom'] {
		for incoming in ['original', 'incoming', 'custom'] {
			for pacnew in [false, true] {
				cases << installfixtures.Scenario{ name: 'hash-${local}-${incoming}-${pacnew}', local_text: local, incoming: incoming, pacnew: pacnew }
			}
		}
	}
	cases << [
		installfixtures.Scenario{ name: 'fresh', installed: false, missing_local: true },
		installfixtures.Scenario{ name: 'fresh-unowned', installed: false },
		installfixtures.Scenario{ name: 'reinstall', version: '1-1' },
		installfixtures.Scenario{ name: 'downgrade', version: '0.5-1' },
		installfixtures.Scenario{ name: 'missing-local', missing_local: true },
		installfixtures.Scenario{ name: 'missing-hash', missing_hash: true },
		installfixtures.Scenario{ name: 'add-backup', old_backup: false },
		installfixtures.Scenario{ name: 'drop-backup', new_backup: false, local_text: 'custom' },
		installfixtures.Scenario{ name: 'drop-backup-nosave', new_backup: false, local_text: 'custom', no_save: true },
		installfixtures.Scenario{ name: 'local-symlink', local_symlink: true, local_text: 'custom' },
		installfixtures.Scenario{ name: 'noupgrade', no_upgrade: ['etc/*'] },
		installfixtures.Scenario{ name: 'noupgrade-negated', no_upgrade: ['etc/*', '!etc/app.conf'] },
		installfixtures.Scenario{ name: 'noextract', no_extract: ['etc/*'] },
		installfixtures.Scenario{ name: 'noextract-negated', no_extract: ['etc/*', '!etc/app.conf'] },
		installfixtures.Scenario{ name: 'db-only', db_only: true },
		installfixtures.Scenario{ name: 'all-deps', all_deps: true },
		installfixtures.Scenario{ name: 'all-explicit', all_explicit: true },
		installfixtures.Scenario{ name: 'both-reasons', all_deps: true, all_explicit: true },
		installfixtures.Scenario{ name: 'check-space', check_space: true },
		installfixtures.Scenario{ name: 'db-only-space', db_only: true, check_space: true },
		installfixtures.Scenario{ name: 'two-targets', second: true },
		installfixtures.Scenario{ name: 'interrupt-last', interrupt: true },
		installfixtures.Scenario{ name: 'interrupt-first', second: true, interrupt: true },
		installfixtures.Scenario{ name: 'remove-victim', remove_victim: true },
		installfixtures.Scenario{ name: 'mtree', mtree: true },
	]
	for scenario in cases {
		base := os.join_path(dir, scenario.name)
		reference := installfixtures.create(os.join_path(base, 'reference'), scenario)!
		native := installfixtures.create(os.join_path(base, 'native'), scenario)!
		expected := install_reference(reference, scenario)!
		actual := install_native(native, scenario)!
		assert actual == expected, '${scenario.name}\nnative: ${actual}\nreference: ${expected}'
		assert installfixtures.snapshot(native.root)! == installfixtures.snapshot(reference.root)!, scenario.name
		assert installfixtures.snapshot(native.db)! == installfixtures.snapshot(reference.db)!, scenario.name
	}
}
