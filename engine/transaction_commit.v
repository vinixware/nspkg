// transaction lifecycle and extension ordering follow trans.c and remove.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

pub enum CommitEventKind {
	transaction_start
	transaction_done
	package_remove_start
	package_remove_done
	pacsave_created
	scriptlet_info
	hook_start
	hook_done
	hook_run_start
	hook_run_done
	file_conflicts_start
	file_conflicts_done
	keyring_start
	keyring_done
	key_download_start
	key_download_done
	integrity_start
	integrity_done
	load_start
	load_done
	package_install_start
	package_install_done
	pacnew_created
	diskspace_start
	diskspace_done
}

pub enum PackageOperation {
	install = 1
	upgrade
	reinstall
	downgrade
	remove
}

pub enum CommitProgressKind {
	remove
	add
	upgrade
	downgrade
	reinstall
	file_conflicts
	integrity
	load
	keyring
	diskspace
}

pub struct CommitEvent {
pub:
	kind            CommitEventKind
	old_package     &Package = unsafe { nil }
	new_package     &Package = unsafe { nil }
	file            string
	line            string
	when            HookWhen
	name            string
	description     string
	has_description bool
	position        int
	total           int
	operation       PackageOperation
	from_no_upgrade bool
}

pub struct CommitProgress {
pub:
	kind    CommitProgressKind
	package string
	percent int
	total   int
	current int
}

pub type CommitCallback = fn (voidptr, CommitEvent)
pub type CommitProgressCallback = fn (voidptr, CommitProgress)

pub fn (mut handle Handle) set_commit_callback(callback CommitCallback, context voidptr) ! {
	handle.check()!
	handle.commit_callback = callback
	handle.commit_context = context
}

pub fn (mut handle Handle) set_commit_progress_callback(callback CommitProgressCallback, context voidptr) ! {
	handle.check()!
	handle.commit_progress_callback = callback
	handle.commit_progress_context = context
}

fn (handle &Handle) commit_event(event CommitEvent) {
	if voidptr(handle.commit_callback) != unsafe { nil } {
		handle.commit_callback(handle.commit_context, event)
	}
}

fn (handle &Handle) commit_progress(package string, percent int, total int, current int) {
	handle.commit_progress_for(.remove, package, percent, total, current)
}

fn (handle &Handle) commit_progress_for(kind CommitProgressKind, package string, percent int, total int, current int) {
	if voidptr(handle.commit_progress_callback) != unsafe { nil } {
		handle.commit_progress_callback(handle.commit_progress_context, CommitProgress{ kind: kind, package: package, percent: percent, total: total, current: current })
	}
}

pub fn (mut handle Handle) commit_transaction() ! {
	mut trans := handle.current_transaction()!
	if trans.state != .prepared { return handle.fail(.trans_not_prepared, '') }
	if trans.flags.has(.nolock) || handle.lockfd < 0 { return handle.fail(.trans_not_locked, '') }
	if trans.add.len == 0 && trans.remove.len == 0 { return }
	if handle.execution_active { return handle.fail(.trans_not_null, 'transaction is executing') }
	handle.execution_active = true
	defer { handle.execution_active = false }
	if trans.add.len > 0 {
		loaded := handle.load_transaction_packages()!
		if !loaded.success { return handle.fail(loaded.kind, '') }
		if trans.flags.has(.download_only) { return }
		handle.complete_file_targets(mut trans)!
		result := handle.check_file_conflicts()!
		if !result.success { return handle.fail(.file_conflicts, '') }
	}
	mut root := handle.open_root_filesystem()!
	defer { root.close() }
	if trans.add.len > 0 && handle.opts.integers[.check_space] != 0 && !trans.flags.has(.db_only) {
		handle.commit_event(CommitEvent{ kind: .diskspace_start })
		handle.check_install_space(mut root, trans)!
		handle.commit_event(CommitEvent{ kind: .diskspace_done })
	}
	for pkg in trans.remove {
		if !trans.flags.has(.db_only) {
			if pkg.load_error != '' { return handle.fail(.db_invalid, pkg.load_error) }
			for file in pkg.files {
				validate_package_path(file.name) or { return handle.fail(.pkg_cant_remove, err.msg()) }
			}
		}
	}
	if !trans.flags.has(.no_hooks) {
		handle.run_hooks(mut root, trans, .pre_transaction) or { return handle.fail(.trans_hook_failed, err.msg()) }
	}
	trans.state = .committing
	handle.record_action('transaction started\n')
	mut completed_transaction := false
	defer { if !completed_transaction { handle.record_failed_transaction() } }
	mut completed_packages := 0
	handle.commit_event(CommitEvent{ kind: .transaction_start })
	for index, pkg in trans.remove {
		if trans.state == .interrupted { break }
		handle.commit_event(CommitEvent{ kind: .package_remove_start, operation: .remove, old_package: pkg })
		if !trans.flags.has(.no_scriptlet) && pkg.scriptlet {
			handle.run_package_scriptlet(mut root, pkg, 'pre_remove', pkg.version, none) or { handle.diagnostics << 'pre_remove ${pkg.name}: ${err.msg()}' }
		}
		if !trans.flags.has(.db_only) {
			handle.remove_package_files(mut root, pkg, unsafe { nil }, index + 1, trans.remove.len)!
		}
		handle.record_action('removed ${pkg.name} (${pkg.version})\n')
		if !trans.flags.has(.no_scriptlet) && pkg.scriptlet {
			handle.run_package_scriptlet(mut root, pkg, 'post_remove', pkg.version, none) or { handle.diagnostics << 'post_remove ${pkg.name}: ${err.msg()}' }
		}
		handle.commit_event(CommitEvent{ kind: .package_remove_done, operation: .remove, old_package: pkg })
		handle.remove_installed_record(pkg)!
		completed_packages++
	}
	if trans.add.len > 0 {
		handle.execute_install_packages(mut root, mut trans) or {
			handle.log(.error, localized_message('could not commit transaction\n'))
			return err
		}
	} else if completed_packages == trans.remove.len {
		handle.run_ldconfig(mut root) or { handle.diagnostics << 'ldconfig: ${err.msg()}' }
	}
	if trans.state == .interrupted {
		handle.record_action('transaction interrupted\n')
	} else {
		handle.commit_event(CommitEvent{ kind: .transaction_done })
		handle.record_action('transaction completed\n')
		if !trans.flags.has(.no_hooks) {
			handle.run_hooks(mut root, trans, .post_transaction) or { handle.diagnostics << 'post-transaction hooks: ${err.msg()}' }
		}
	}
	trans.state = .committed
	completed_transaction = true
}
