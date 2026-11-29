module coracle

import nspkg.engine
import nspkg.tests.archivefixtures
import os

struct FileCheckTrace {
mut:
	handle   &Handle = unsafe { nil }
	events   []string
	progress []string
}

fn reference_file_check_event(context voidptr, event &Event) {
	mut trace := unsafe { &FileCheckTrace(context) }
	match unsafe { event.type_ } {
		.fileconflicts_start { trace.events << 'start' }
		.fileconflicts_done { trace.events << 'done' }
		.transaction_start { trace.handle.trans_interrupt() or { assert false, err.msg() } }
		else {}
	}
}

fn native_file_check_event(context voidptr, event engine.CommitEvent) {
	mut trace := unsafe { &FileCheckTrace(context) }
	if event.kind == .file_conflicts_start { trace.events << 'start' }
	if event.kind == .file_conflicts_done { trace.events << 'done' }
}

fn reference_file_check_progress(context voidptr, kind Progress, name &u8, percent i32, total uint, current uint) {
	if kind != .conflicts_start { return }
	assert unsafe { cstring_to_vstring(name) } == ''
	mut trace := unsafe { &FileCheckTrace(context) }
	trace.progress << '${percent}:${total}:${current}'
}

fn native_file_check_progress(context voidptr, progress engine.CommitProgress) {
	if progress.kind != .file_conflicts { return }
	mut trace := unsafe { &FileCheckTrace(context) }
	trace.progress << '${progress.percent}:${progress.total}:${progress.current}'
}

fn file_check_local(db string, name string, files []string) ! {
	entry := os.join_path(db, 'local', '${name}-1-1')
	os.mkdir_all(entry)!
	os.write_file(os.join_path(entry, 'desc'), '%DESC%\nInstalled\n\n')!
	mut sorted := files.clone()
	sorted.sort()
	os.write_file(os.join_path(entry, 'files'), '%FILES%\n${sorted.join('\n')}\n\n')!
}

fn file_check_archive(base string, name string, files []string, backup bool) !string {
	path := os.join_path(base, '${name}.pkg.tar')
	mut entries := [archivefixtures.Entry{
		name: '.PKGINFO'
		text: 'pkgname = ${name}\npkgver = 2-1\n' + if backup {
			'backup = f\n'
		} else {
			''
		}
	}]
	for file in files {
		entries << archivefixtures.Entry{
			name:      file
			text:      if file.ends_with('/') {
				''
			} else {
				'new'
			}
			directory: file.ends_with('/')
		}
	}
	archivefixtures.write(path, entries, false)!
	return path
}

fn file_check_fixture(base string, scenario string) ![]string {
	root := os.join_path(base, 'root')
	db := os.join_path(base, 'db')
	os.mkdir_all(root)!
	os.mkdir_all(os.join_path(db, 'local'))!
	os.write_file(os.join_path(db, 'local', 'ALPM_DB_VERSION'), '9\n')!
	mut files := ['f']
	if scenario == 'empty' { files.clear() }
	if scenario in ['existing-dir', 'file-to-dir-own', 'file-to-dir-foreign', 'transfer-dir',
		'symlink-dir', 'target-dir-file', 'target-directories'] {
		files = ['f/']
	}
	if scenario in ['file-to-dir-own', 'file-to-dir-foreign', 'transfer-dir'] { files << 'f/child' }
	if scenario in ['unowned', 'owned', 'same-owner', 'remove-owner', 'transfer', 'transfer-dir',
		'file-to-dir-own', 'file-to-dir-foreign', 'backup-unowned', 'backup-owned', 'noextract',
		'noupgrade'] {
		os.write_file(os.join_path(root, 'f'), 'old')!
	}
	if scenario in ['existing-dir', 'dir-to-file-owned-empty', 'dir-to-file-owned-content',
		'dir-to-file-unowned-content', 'dir-to-file-shared', 'dir-to-file-unowned', 'remove-directory',
		'old-file-now-directory'] {
		os.mkdir_all(os.join_path(root, 'f'))!
	}
	if scenario in ['dir-to-file-owned-content', 'dir-to-file-unowned-content', 'remove-directory'] {
		os.write_file(os.join_path(root, 'f', 'child'), 'old')!
	}
	if scenario in ['owned', 'remove-owner', 'file-to-dir-foreign', 'transfer', 'transfer-dir',
		'backup-owned'] {
		file_check_local(db, 'other', ['f'])!
	}
	if scenario in ['same-owner', 'file-to-dir-own', 'old-file-now-directory'] {
		file_check_local(db, 'app', ['f'])!
	}
	if scenario in ['dir-to-file-owned-empty', 'dir-to-file-unowned-content', 'dir-to-file-shared'] {
		file_check_local(db, 'app', ['f/'])!
	}
	if scenario == 'dir-to-file-owned-content' { file_check_local(db, 'app', ['f/', 'f/child'])! }
	if scenario == 'dir-to-file-shared' { file_check_local(db, 'other', ['f/'])! }
	if scenario == 'remove-directory' { file_check_local(db, 'other', ['f/', 'f/child'])! }
	if scenario in ['symlink-file', 'symlink-dir'] {
		os.mkdir_all(os.join_path(root, 'destination'))!
		os.symlink('destination', os.join_path(root, 'f'))!
	}
	mut archives := [file_check_archive(base, 'app', files, scenario in [
		'backup-unowned',
		'backup-owned',
	])!]
	if scenario in ['transfer', 'transfer-dir'] {
		archives << file_check_archive(base, 'other', ['g'], false)!
	}
	if scenario == 'target-files' { archives << file_check_archive(base, 'second', ['f'], false)! }
	if scenario in ['target-file-dir', 'target-directories'] {
		archives << file_check_archive(base, 'second', ['f/'], false)!
	}
	if scenario == 'target-dir-file' {
		archives << file_check_archive(base, 'second', ['f'], false)!
	}
	return archives
}

fn test_native_file_conflicts_match_c_ownership_overwrite_order_events_and_progress() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-file-conflict-parity-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for scenario in ['empty', 'new', 'unowned', 'owned', 'same-owner', 'existing-dir', 'file-to-dir-own',
		'file-to-dir-foreign', 'dir-to-file-owned-empty', 'dir-to-file-owned-content',
		'dir-to-file-unowned-content', 'dir-to-file-shared', 'dir-to-file-unowned',
		'old-file-now-directory', 'remove-owner', 'remove-directory', 'transfer', 'transfer-dir',
		'backup-unowned', 'backup-owned', 'noextract', 'noupgrade', 'symlink-file', 'symlink-dir',
		'target-files', 'target-file-dir', 'target-dir-file', 'target-directories'] {
		for option in ['default', 'no-conflicts', 'db-only'] {
			for overwrite in ['none', 'relative', 'rooted', 'negated'] {
				dir := os.join_path(base, scenario, option, overwrite)
				archives := file_check_fixture(dir, scenario)!
				root := os.join_path(dir, 'root')
				dbpath := os.join_path(dir, 'db')
				old := initialize(root, dbpath)!
				defer { old.release() or { eprintln(err) } }
				mut native := engine.initialize(root, dbpath)!
				defer { native.release() or { eprintln(err) } }
				mut expected := &FileCheckTrace{ handle: old }
				mut actual := &FileCheckTrace{}
				old.option_set_eventcb(reference_file_check_event, expected)!
				old.option_set_progresscb(reference_file_check_progress, expected)!
				native.set_commit_callback(native_file_check_event, actual)!
				native.set_commit_progress_callback(native_file_check_progress, actual)!
				patterns := match overwrite {
					'relative' { ['f*'] }
					'rooted' { [root + '/f*'] }
					'negated' { ['f*', '!f'] }
					else { []string{} }
				}
				for pattern in patterns {
					old.option_add_overwrite_file(pattern)!
					native.add_string_list(.overwrite_files, pattern)!
				}
				if scenario == 'noextract' {
					old.option_add_no_extract('f')!
					native.add_string_list(.no_extract, 'f')!
				}
				if scenario == 'noupgrade' {
					old.option_add_noupgrade('f')!
					native.add_string_list(.no_upgrade, 'f')!
				}
				mut flags := TransFlag.no_deps | .no_hooks | .no_scriptlet
				if option == 'no-conflicts' { flags |= .no_conflicts }
				if option == 'db-only' { flags |= .db_only }
				old.trans_init(flags)!
				defer { old.trans_release() or { eprintln(err) } }
				// the native preflight borrows the root but takes no database lock.
				native.start_transaction(unsafe { engine.TransactionFlag(flags | .nolock) })!
				defer { native.release_transaction() or { eprintln(err) } }
				for archive in archives {
					old.add_pkg(old.pkg_load(archive, 1, 0)!)!
					native.add_package(native.load_package(archive, true, 0)!)!
				}
				if scenario in ['remove-owner', 'remove-directory'] {
					old_db := old.get_localdb()!
					mut db := native.local_database()!
					old.remove_pkg(old_db.get_pkg('other') or { return error('missing reference owner') })!
					native.remove_package(db.get_pkg('other') or { return error('missing native owner') })!
				}
				old.trans_prepare()!.free()
				assert native.prepare_transaction()!.success
				mut data := &List(unsafe { nil })
				status := C.oracle_alpm_trans_commit(old, &data)
				mut reference := []engine.FileConflict{}
				if status != 0 {
					assert old.errno() == .file_conflicts
					mut node := data
					for node != unsafe { nil } {
						conflict := unsafe { &FileConflict(node.data) }
						reference << engine.FileConflict{ target: unsafe { cstring_to_vstring(conflict.target) }, kind: unsafe { engine.FileConflictKind(conflict.type_) }, file: unsafe { cstring_to_vstring(conflict.file) }, conflicting_target: unsafe { cstring_to_vstring(conflict.ctarget) } }
						conflict.free()
						node = node.next
					}
				}
				data.free()
				result := native.check_file_conflicts()!
				label := '${scenario}/${option}/${overwrite}'
				assert result.success == (status == 0), label
				assert result.conflicts == reference, '${label}: ${result.conflicts} != ${reference}'
				assert actual.events == expected.events, '${label}: ${actual.events} != ${expected.events}'
				assert actual.progress == expected.progress, '${label}: ${actual.progress} != ${expected.progress}'
				assert native.transaction_state()! == .prepared
			}
		}
	}
}
