module engine

import nspkg.tests.installfixtures
import os

enum ActionFault {
	archive_removed
	payload_directory
	database_entry
	metadata_link
}

struct ActionFaultTrace {
	fault    ActionFault
	archive  string
	payload  string
	entry    string
	sentinel string
mut:
	injected bool
}

fn inject_action_fault(context voidptr, event CommitEvent) {
	mut trace := unsafe { &ActionFaultTrace(context) }
	if event.kind != .package_install_start || trace.injected { return }
	match trace.fault {
		.archive_removed { os.rm(trace.archive) or { assert false, err.msg() } }
		.payload_directory { os.mkdir(trace.payload) or { assert false, err.msg() } }
		.database_entry { os.write_file(trace.entry, 'occupied') or { assert false, err.msg() } }
		.metadata_link { return }
	}
	trace.injected = true
}

fn inject_action_metadata_fault(context voidptr, event CommitProgress) {
	mut trace := unsafe { &ActionFaultTrace(context) }
	if trace.fault != .metadata_link || trace.injected || event.kind != .add { return }
	if !os.is_dir(trace.entry) { return }
	os.symlink(trace.sentinel, os.join_path(trace.entry, 'desc')) or { assert false, err.msg() }
	trace.injected = true
}

fn test_commit_failure_logs_cannot_claim_success_or_replace_the_transaction_error() ! {
	base := os.join_path(os.vtmp_dir(), 'native-action-failures-${os.getpid()}')
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for fault in [ActionFault.archive_removed, .payload_directory, .database_entry, .metadata_link] {
		directory := os.join_path(base, fault.str())
		fixture := installfixtures.create(directory, installfixtures.Scenario{ name: fault.str(), installed: false, missing_local: true, new_backup: false })!
		mut handle := initialize(fixture.root, fixture.db)!
		logfile := if fault == .archive_removed {
			os.join_path(directory, 'absent', 'actions.log')
		} else {
			os.join_path(directory, 'actions.log')
		}
		handle.set_string_option(.logfile, logfile)!
		mut trace := &ActionFaultTrace{
			fault:    fault
			archive:  fixture.archives[0]
			payload:  os.join_path(fixture.root, 'usr/bin/app')
			entry:    os.join_path(fixture.db, 'local', 'app-2-1')
			sentinel: os.join_path(directory, 'outside-sentinel')
		}
		os.write_file(trace.sentinel, 'untouched')!
		handle.set_commit_callback(inject_action_fault, trace)!
		handle.set_commit_progress_callback(inject_action_metadata_fault, trace)!
		handle.start_transaction(.no_deps | .no_hooks | .no_scriptlet)!
		handle.add_package(handle.load_package(fixture.archives[0], true, 0)!)!
		assert handle.prepare_transaction()!.success
		mut failed := false
		handle.commit_transaction() or {
			failed = true
			assert err.code() == int(Errno.trans_abort), '${fault}: ${err}'
			assert handle.errno() == .trans_abort, '${fault}: ${handle.error()}'
		}
		assert failed, fault.str()
		assert trace.injected
		assert !handle.execution_active
		assert 'app' !in handle.local.by_name
		assert os.read_file(trace.sentinel)! == 'untouched'
		if fault == .archive_removed {
			assert handle.diagnostics.any(it.starts_with('could not write action log:'))
			assert !os.exists(logfile)
		} else {
			lines := os.read_lines(logfile)!.map(it.all_after('] ').replace(handle.root, 'ROOT/'))
			assert lines[0] == '[ALPM] transaction started'
			assert lines.last() == '[ALPM] transaction failed'
			assert !lines.any(it.starts_with('[ALPM] installed ') || it == '[ALPM] transaction completed')
			match fault {
				.payload_directory {
					assert '[ALPM] error: problem occurred while installing app' in lines
				}
				.database_entry {
					assert '[ALPM] error: could not create database entry app-2-1' in lines
				}
				.metadata_link {
					assert '[ALPM] error: could not update database entry app-2-1' in lines
				}
				else {}
			}
		}
		handle.release_transaction()!
		handle.release()!
	}
}

fn test_preflight_failure_does_not_write_transaction_started_or_failed() ! {
	base := os.join_path(os.vtmp_dir(), 'native-action-preflight-${os.getpid()}')
	defer { os.rmdir_all(base) or { eprintln(err) } }
	fixture := installfixtures.create(base, installfixtures.Scenario{ name: 'preflight', installed: false, missing_local: true })!
	os.write_file(os.join_path(fixture.root, 'usr/bin/app'), 'unowned')!
	mut handle := initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	logfile := os.join_path(base, 'actions.log')
	handle.set_string_option(.logfile, logfile)!
	handle.start_transaction(.no_deps | .no_hooks | .no_scriptlet)!
	defer { handle.release_transaction() or { eprintln(err) } }
	handle.add_package(handle.load_package(fixture.archives[0], true, 0)!)!
	assert handle.prepare_transaction()!.success
	mut failed := false
	handle.commit_transaction() or {
		failed = true
		assert err.code() == int(Errno.file_conflicts)
	}
	assert failed
	assert !os.exists(logfile)
}

struct RemovalLogFault {
	directory string
}

fn block_action_removal(context voidptr, event CommitEvent) {
	if event.kind != .package_remove_start { return }
	trace := unsafe { &RemovalLogFault(context) }
	os.chmod(trace.directory, 0o500) or { assert false, err.msg() }
}

fn test_failed_unlink_records_failure_and_keeps_the_installed_database_entry() ! {
	// a root caller can bypass the directory's owner write restriction.
	if C.geteuid() == 0 { return }
	base := os.join_path(os.vtmp_dir(), 'native-action-remove-failure-${os.getpid()}')
	defer { os.rmdir_all(base) or { eprintln(err) } }
	fixture := installfixtures.create(base, installfixtures.Scenario{ name: 'remove-failure' })!
	directory := os.join_path(fixture.root, 'usr/bin')
	defer { os.chmod(directory, 0o755) or { eprintln(err) } }
	mut handle := initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	logfile := os.join_path(base, 'actions.log')
	handle.set_string_option(.logfile, logfile)!
	handle.set_commit_callback(block_action_removal, &RemovalLogFault{ directory: directory })!
	handle.start_transaction(.no_deps | .no_hooks | .no_scriptlet)!
	defer { handle.release_transaction() or { eprintln(err) } }
	mut local := handle.local_database()!
	target := local.get_pkg('app') or { return error('missing removal target') }
	handle.remove_package(target)!
	assert handle.prepare_transaction()!.success
	mut failed := false
	handle.commit_transaction() or {
		failed = true
		assert err.code() == int(Errno.pkg_cant_remove)
		assert handle.errno() == .pkg_cant_remove
	}
	assert failed
	assert 'app' in handle.local.by_name
	assert os.exists(os.join_path(fixture.db, 'local', 'app-1-1', 'desc'))
	lines := os.read_lines(logfile)!.map(it.all_after('] ').replace(handle.root, 'ROOT/'))
	assert lines[0] == '[ALPM] transaction started'
	assert lines.any(it.starts_with('[ALPM] error: cannot remove ROOT/usr/bin/app ('))
	assert lines.last() == '[ALPM] transaction failed'
	assert !lines.any(it.starts_with('[ALPM] removed ') || it == '[ALPM] transaction completed')
}
