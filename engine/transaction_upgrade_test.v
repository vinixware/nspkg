module engine

import nspkg.tests.archivefixtures
import os

struct UpgradeMutation {
	later &Package
mut:
	names []string
}

fn mutate_next_replacement(context voidptr, old &Package, candidate &Package, db &Database) bool {
	mut mutation := unsafe { &UpgradeMutation(context) }
	mutation.names << candidate.name
	mut later := mutation.later
	later.replaces = [dep_from_string(old.name)]
	mut owner := db.owner
	owner.set_error(.pkg_ignored, candidate.name)
	return false
}

fn test_live_upgrade_scan_observes_later_replacements_and_trailing_errno_reset() ! {
	for trailing in [false, true] {
		mut handle := &Handle{}
		old := &Package{ name: 'old', desc_loaded: true }
		handle.local = &Database{ owner: handle, is_local: true, loaded: true, packages: [old] }
		first := &Package{ name: 'first', desc_loaded: true, replaces: [dep_from_string('old')] }
		later := &Package{ name: 'later', desc_loaded: true }
		mut db := &Database{ owner: handle, loaded: true, packages: [first, later] }
		if trailing { db.packages << &Package{ name: 'last', desc_loaded: true } }
		handle.sync_dbs = [db]
		mut mutation := &UpgradeMutation{ later: later }
		handle.set_dependency_questions(DependencyQuestions{ context: mutation, replace_package: mutate_next_replacement })!
		handle.start_transaction(.nolock)!
		handle.plan_system_upgrade(false)!
		assert mutation.names == ['first', 'later']
		assert handle.errno() == if trailing { Errno.ok } else { Errno.pkg_ignored }
		handle.release_transaction()!
		handle.release()!
	}
}

fn update_earlier_repo_on_verification(mut handle Handle, _ string, _ string, _ u32) ! {
	mut pkg := handle.sync_dbs[0].packages[0]
	pkg.replaces = [dep_from_string('old-b')]
}

fn test_quiet_upgrade_rechecks_replacements_after_lazy_repository_verification() ! {
	dir := os.join_path(os.vtmp_dir(), 'upgrade-verification-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	path := os.join_path(dir, 'extra.db')
	archivefixtures.write(path, [archivefixtures.Entry{ name: 'extra-1-1/desc', text: '%NAME%\nextra\n\n' }], false)!
	mut handle := &Handle{ verify_database: update_earlier_repo_on_verification }
	first := &Package{ name: 'old-a', desc_loaded: true }
	second := &Package{ name: 'old-b', origin: .local_db, local_path: dir }
	handle.local = &Database{
		owner:    handle
		is_local: true
		loaded:   true
		packages: [
			first,
			second,
		]
	}
	candidate := &Package{ name: 'replacement', desc_loaded: true }
	handle.sync_dbs = [
		&Database{ name: 'core', owner: handle, loaded: true, packages: [candidate] },
		&Database{ name: 'extra', path: path, owner: handle, siglevel: 1024 },
	]
	handle.start_transaction(.nolock)!
	handle.plan_system_upgrade(false)!
	assert candidate.replaces.map(it.name()) == ['old-b']
	// Checking whether old-b is ignored loads its description even when the
	// replacement question has no callback.
	assert second.diagnostics.len == 1
	assert handle.transaction.add.len == 0
	handle.release_transaction()!
	handle.release()!
}
