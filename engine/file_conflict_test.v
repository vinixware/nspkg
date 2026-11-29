module engine

import nspkg.tests.archivefixtures
import os

struct FileCheckReentry {
mut:
	handle  &Handle
	checked bool
}

fn file_check_reentry(context voidptr, event CommitEvent) {
	if event.kind != .file_conflicts_start { return }
	mut state := unsafe { &FileCheckReentry(context) }
	state.handle.release_transaction() or { state.checked = err.code() == int(Errno.trans_not_null) }
	if _ := state.handle.check_file_conflicts() {
		assert false
	}
	assert state.handle.errno() == .trans_not_null
}

fn test_file_conflict_guards_metadata_paths_reentry_and_readonly_transfer_plan() ! {
	base := os.join_path(os.vtmp_dir(), 'native-file-conflict-${os.getpid()}')
	root := os.join_path(base, 'root')
	dbpath := os.join_path(base, 'db')
	os.mkdir_all(root)!
	os.mkdir_all(dbpath)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut handle := initialize(root, dbpath)!
	defer { handle.release() or { eprintln(err) } }
	if _ := handle.check_file_conflicts() {
		assert false
	}
	assert handle.errno() == .trans_null
	handle.start_transaction(.no_deps | .no_hooks | .no_scriptlet)!
	if _ := handle.check_file_conflicts() {
		assert false
	}
	assert handle.errno() == .trans_not_prepared
	handle.release_transaction()!
	archive := os.join_path(base, 'app.pkg.tar')
	archivefixtures.write(archive, [
		archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = app\npkgver = 2-1\n' },
		archivefixtures.Entry{ name: 'file', text: 'new' },
	], false)!
	partial := handle.load_package(archive, false, 0)!
	handle.start_transaction(.no_deps | .no_hooks | .no_scriptlet)!
	handle.add_package(partial)!
	assert handle.prepare_transaction()!.success
	if _ := handle.check_file_conflicts() {
		assert false
	}
	assert handle.errno() == .wrong_args
	assert handle.transaction_state()! == .prepared
	handle.release_transaction()!
	mut old := Package{ name: 'other', version: '1-1', files: [PackageFile{ name: 'file' }] }
	mut db := handle.local_database()!
	db.prepare_local_package(&old)!
	db.write_local_package(mut old, true, true)!
	db.invalidate()!
	os.write_file(os.join_path(root, 'file'), 'old')!
	mut app := handle.load_package(archive, true, 0)!
	mut other := &Package{ name: 'other', version: '2-1', origin: .file, owner: handle, files_loaded: true, desc_loaded: true, files: [PackageFile{ name: 'new-name' }] }
	handle.start_transaction(.no_deps | .no_hooks | .no_scriptlet)!
	defer { handle.release_transaction() or { eprintln(err) } }
	handle.add_package(app)!
	handle.add_package(other)!
	assert handle.prepare_transaction()!.success
	mut state := &FileCheckReentry{ handle: handle }
	handle.set_commit_callback(file_check_reentry, state)!
	assert handle.check_file_conflicts()!.success
	assert state.checked
	assert handle.transaction.skip_remove == ['file']
	assert handle.transaction_file_conflicts()!.len == 0
	assert os.read_file(os.join_path(root, 'file'))! == 'old'
	installed := db.get_pkg('other') or { return error('missing installed owner') }
	assert installed.version == '1-1'
	assert !os.exists(os.join_path(root, 'new-name'))
	app.files = [PackageFile{ name: '../outside' }]
	if _ := handle.check_file_conflicts() {
		assert false
	}
	assert handle.errno() == .pkg_invalid
	assert !handle.execution_active
	assert !handle.transaction.checking_files
	assert handle.transaction_state()! == .prepared
}

fn test_file_conflicts_retain_the_plan_and_errno_after_callbacks() ! {
	base := os.join_path(os.vtmp_dir(), 'native-file-conflict-errors-${os.getpid()}')
	os.mkdir_all(os.join_path(base, 'root'))!
	os.mkdir_all(os.join_path(base, 'db'))!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut handle := initialize(os.join_path(base, 'root'), os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	os.write_file(os.join_path(base, 'root', 'file'), 'unowned')!
	mut pkg := &Package{ name: 'app', version: '1-1', origin: .file, owner: handle, files_loaded: true, desc_loaded: true, files: [PackageFile{ name: 'file' }] }
	handle.start_transaction(.no_deps | .no_hooks | .no_scriptlet)!
	defer { handle.release_transaction() or { eprintln(err) } }
	handle.add_package(pkg)!
	assert handle.prepare_transaction()!.success
	mut state := &FileCheckReentry{ handle: handle }
	handle.set_commit_callback(file_check_reentry, state)!
	result := handle.check_file_conflicts()!
	assert !result.success
	assert handle.errno() == .file_conflicts
	assert result.conflicts == [FileConflict{ target: 'app', kind: .filesystem, file: handle.root + 'file' }]
	assert handle.transaction_file_conflicts()! == result.conflicts
	if _ := handle.commit_transaction() {
		assert false
	}
	assert handle.errno() == .file_conflicts
	assert os.read_file(os.join_path(base, 'root', 'file'))! == 'unowned'
}

fn test_target_file_conflicts_skip_sorted_runs_and_keep_directory_and_duplicate_matches() {
	handle := &Handle{ root: '/' }
	mut first := &Package{ name: 'first' }
	mut second := &Package{ name: 'second' }
	for index in 0 .. 24 {
		first.files << PackageFile{ name: 'p-${index:02}' }
		second.files << PackageFile{ name: 'b-${index:02}' }
	}
	for name in ['shared', 'shared-variant', 'tree/', 'twin', 'twin'] {
		first.files << PackageFile{ name: name }
	}
	for name in ['shared/', 'tree', 'twin', 'twin'] {
		second.files << PackageFile{ name: name }
	}
	mut conflicts := []FileConflict{}
	handle.target_file_conflicts(first, second, true, mut conflicts)
	assert conflicts.map(it.file) == ['/shared', '/tree/', '/twin', '/twin']
	conflicts.clear()
	handle.target_file_conflicts(second, first, true, mut conflicts)
	assert conflicts.map(it.file) == ['/shared/', '/tree', '/twin', '/twin']
}

fn test_old_package_conflict_lookup_handles_repeated_and_reordered_entries() ! {
	base := os.join_path(os.vtmp_dir(), 'file-conflict-upgrade-order-${os.getpid()}')
	dir := os.join_path(base, 'root')
	dbpath := os.join_path(base, 'db')
	os.mkdir_all(dir)!
	os.mkdir_all(dbpath)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut handle := initialize(dir, dbpath)!
	defer { handle.release() or { eprintln(err) } }
	mut db := handle.local_database()!
	mut old := Package{
		name:    'app'
		version: '1-1'
		files:   [PackageFile{ name: 'a' }, PackageFile{ name: 'z' }]
	}
	db.prepare_local_package(&old)!
	db.write_local_package(mut old, true, true)!
	for file in old.files { os.write_file(os.join_path(dir, file.name), 'old')! }
	mut next := &Package{
		name:         'app'
		version:      '2-1'
		origin:       .file
		owner:        handle
		desc_loaded:  true
		files_loaded: true
		files:        [PackageFile{ name: 'z' }, PackageFile{ name: 'a' }, PackageFile{ name: 'a' }]
	}
	handle.start_transaction(.no_deps | .no_hooks | .no_scriptlet)!
	defer { handle.release_transaction() or { eprintln(err) } }
	handle.add_package(next)!
	assert handle.prepare_transaction()!.success
	assert handle.check_file_conflicts()!.success
}

fn reorder_conflict_target(context voidptr, progress CommitProgress) {
	if progress.kind != .file_conflicts || progress.current != 1 { return }
	mut pkg := unsafe { &Package(context) }
	pkg.files[1], pkg.files[9] = pkg.files[9], pkg.files[1]
}

fn test_target_file_conflicts_preserve_linear_merge_after_callback_reorders_files() ! {
	base := os.join_path(os.vtmp_dir(), 'file-conflict-progress-order-${os.getpid()}')
	os.mkdir_all(os.join_path(base, 'root'))!
	os.mkdir_all(os.join_path(base, 'db'))!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut handle := initialize(os.join_path(base, 'root'), os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	handle.start_transaction(.no_deps | .no_hooks | .no_scriptlet)!
	defer { handle.release_transaction() or { eprintln(err) } }
	for name in ['first', 'second', 'third'] {
		mut pkg := &Package{ name: name, version: '1-1', origin: .file, owner: handle, desc_loaded: true, files_loaded: true }
		if name == 'second' {
			pkg.files = []PackageFile{len: 9, init: PackageFile{ name: 'a' }}
			pkg.files << PackageFile{ name: 'z' }
			handle.set_commit_progress_callback(reorder_conflict_target, pkg)!
		} else if name == 'third' {
			pkg.files << PackageFile{ name: 'z' }
		}
		handle.add_package(pkg)!
	}
	assert handle.prepare_transaction()!.success
	report := handle.check_file_conflicts()!
	assert report.conflicts == [FileConflict{ target: 'second', kind: .target, file: handle.root + 'z', conflicting_target: 'third' }]
}
