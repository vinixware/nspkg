module engine

import nspkg.tests.archivefixtures
import os

fn install_entry(name string, version string, fields string) archivefixtures.Entry {
	return archivefixtures.Entry{ name: '${name}-${version}/desc', text: '%FILENAME%\n${name}-${version}.pkg.tar.zst\n\n%CSIZE%\n100\n\n' + fields }
}

struct InstallAnswers {
mut:
	skip      bool
	remove    bool
	replace   bool
	questions []string
}

fn install_skip(context voidptr, packages []&Package) bool {
	mut answers := unsafe { &InstallAnswers(context) }
	answers.questions << 'skip:' + packages.map(it.name).join(',')
	return answers.skip
}

fn install_remove(context voidptr, conflict PackageConflict) bool {
	mut answers := unsafe { &InstallAnswers(context) }
	answers.questions << 'conflict:${conflict.package1.name}:${conflict.package2.name}'
	return answers.remove
}

fn install_replace(context voidptr, old &Package, new &Package, db &Database) bool {
	mut answers := unsafe { &InstallAnswers(context) }
	answers.questions << 'replace:${old.name}:${new.name}:${db.name}'
	return answers.replace
}

fn test_install_expansion_reasons_and_skip_unresolvable() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-install-resolve-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), [
		install_entry('app', '1-1', '%DEPENDS%\nvirtual>=2\n\n'),
		install_entry('provider', '1-1', '%DEPENDS%\nleaf\n\n%PROVIDES%\nvirtual=2\n\n'),
		install_entry('leaf', '1-1', ''),
		install_entry('bad', '1-1', '%DEPENDS%\nabsent\n\n'),
	], false)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	mut db := handle.register_syncdb('core', 0)!
	app := db.get_pkg('app') or { return error('app missing') }
	bad := db.get_pkg('bad') or { return error('bad missing') }
	handle.start_transaction(.nolock)!
	handle.add_package(app)!
	handle.add_package(app)!
	assert handle.prepare_transaction()!.success
	assert handle.transaction_add()!.map(it.name) == ['leaf', 'provider', 'app']
	assert handle.transaction_add()!.map(it.reason) == [InstallReason.depend, .depend, .explicit]
	handle.release_transaction()!
	mut answers := &InstallAnswers{}
	handle.set_dependency_questions(DependencyQuestions{ context: answers, skip_unresolvable: install_skip })!
	for skip in [false, true] {
		answers.skip = skip
		handle.start_transaction(.nolock)!
		handle.add_package(bad)!
		handle.add_package(app)!
		result := handle.prepare_transaction()!
		assert result.success == skip
		if skip {
			assert handle.transaction_add()!.map(it.name) == ['leaf', 'provider', 'app']
			assert handle.transaction.unresolvable.map(it.name) == ['bad']
		} else {
			assert result.kind == .unsatisfied_deps
			assert result.missing.map(it.dependency.compute_string()) == ['absent']
		}
		handle.release_transaction()!
	}
	assert answers.questions == ['skip:bad', 'skip:bad']
}

fn test_install_conflicts_and_missing_reverse_dependencies() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-install-conflicts-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'local', 'old-1-1'))!
	os.mkdir_all(os.join_path(dir, 'local', 'consumer-1-1'))!
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
	os.write_file(os.join_path(dir, 'local', 'old-1-1', 'desc'), '')!
	os.write_file(os.join_path(dir, 'local', 'old-1-1', 'files'), '')!
	os.write_file(os.join_path(dir, 'local', 'consumer-1-1', 'desc'), '%DEPENDS%\nold>=1\n\n')!
	os.write_file(os.join_path(dir, 'local', 'consumer-1-1', 'files'), '')!
	archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), [
		install_entry('replacement', '1-1', '%PROVIDES%\nold=1\n\n%CONFLICTS%\nold\n\n'),
		install_entry('incomplete', '1-1', '%CONFLICTS%\nold\n\n'),
	], false)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	mut db := handle.register_syncdb('core', 0)!
	mut answers := &InstallAnswers{}
	handle.set_dependency_questions(DependencyQuestions{ context: answers, remove_conflict: install_remove })!
	for name in ['replacement', 'incomplete'] {
		for remove in [false, true] {
			answers.remove = remove
			handle.start_transaction(.nolock)!
			handle.add_package(db.get_pkg(name) or { return error('target missing') })!
			result := handle.prepare_transaction()!
			if !remove {
				assert result.kind == .conflicting_deps
			} else if name == 'incomplete' {
				assert result.kind == .unsatisfied_deps
				assert result.missing[0].target == 'consumer'
			} else {
				assert result.success
				assert handle.transaction_remove()!.map(it.name) == ['old']
			}
			handle.release_transaction()!
		}
	}
}

fn test_architecture_presence_and_archive_ownership() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-install-architecture-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	handle.add_string_list(.architectures, 'x86_64')!
	for architecture in ['missing', '', 'any', 'x86_64', 'other'] {
		path := os.join_path(dir, 'package.tar')
		arch_line := if architecture == 'missing' { '' } else { 'arch = ${architecture}\n' }
		archivefixtures.write(path, [archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = app\npkgver = 1-1\n' + arch_line }], false)!
		pkg := handle.load_package(path, true, 0)!
		assert pkg.has_architecture == (architecture != 'missing')
		assert voidptr(pkg.owner_handle()!) == voidptr(handle)
		handle.start_transaction(.nolock)!
		handle.add_package(pkg)!
		other := handle.load_package(path, true, 0)!
		if _ := handle.add_package(other) {
			assert false
		}
		assert handle.errno() == .trans_dup_target
		result := handle.prepare_transaction()!
		assert result.success == (architecture in ['missing', 'any', 'x86_64'])
		if !result.success {
			assert result.kind == .pkg_invalid_arch
		}
		handle.release_transaction()!
	}
	if _ := handle.load_package(os.join_path(dir, 'package.tar'), true, 1) {
		assert false
	}
	assert handle.errno() == .pkg_missing_sig
	if _ := handle.load_package('', true, 0) {
		assert false
	}
	assert handle.errno() == .wrong_args
	if _ := handle.load_package(os.join_path(dir, 'missing'), true, 0) {
		assert false
	}
	assert handle.errno() == .pkg_not_found
}

fn test_cached_download_sizes_and_missing_filename() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-install-cache-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	os.mkdir_all(os.join_path(dir, 'cache'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), [
		install_entry('app', '1-1', ''),
		archivefixtures.Entry{ name: 'missing-1-1/desc', text: '%DESC%\nNo filename\n\n' },
		archivefixtures.Entry{ name: 'also-missing-1-1/desc', text: '%DESC%\nNo filename either\n\n' },
	], false)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	handle.add_string_list(.cache_dirs, os.join_path(dir, 'cache'))!
	mut db := handle.register_syncdb('core', 0)!
	mut pkg := db.get_pkg('app') or { return error('package missing') }
	for partial_size in [0, 15, 101] {
		path := os.join_path(dir, 'cache', pkg.filename + '.part')
		os.write_file_array(path, []u8{len: partial_size})!
		handle.start_transaction(.nolock)!
		handle.add_package(pkg)!
		assert handle.prepare_transaction()!.success
		assert handle.package_download_size(mut pkg)! == if partial_size < 100 {
			100 - partial_size
		} else {
			0
		}
		handle.release_transaction()!
	}
	os.write_file(os.join_path(dir, 'cache', pkg.filename), 'cached')!
	handle.start_transaction(.nolock)!
	handle.add_package(pkg)!
	assert handle.prepare_transaction()!.success
	assert handle.package_download_size(mut pkg)! == 0
	handle.release_transaction()!
	for targets in [['missing'], ['missing', 'also-missing']] {
		handle.start_transaction(.nolock)!
		for name in targets {
			handle.add_package(db.get_pkg(name) or { return error('missing invalid package') })!
		}
		if _ := handle.prepare_transaction() {
			assert false
		}
		assert handle.errno() == .pkg_invalid_name
		handle.release_transaction()!
	}
}

fn test_needed_and_duplicate_target_admission() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-install-admission-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	os.mkdir_all(os.join_path(dir, 'local', 'app-1-1'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
	os.write_file(os.join_path(dir, 'local', 'app-1-1', 'desc'), '')!
	os.write_file(os.join_path(dir, 'local', 'app-1-1', 'files'), '')!
	archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), [install_entry('app', '1-1', '')], false)!
	archivefixtures.write(os.join_path(dir, 'sync', 'extra.db'), [install_entry('app', '2-1', '')], false)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	mut core := handle.register_syncdb('core', 0)!
	mut extra := handle.register_syncdb('extra', 0)!
	mut pkg := core.get_pkg('app') or { return error('package missing') }
	pkg.reason = .depend
	handle.start_transaction(.nolock | .needed)!
	handle.add_package(pkg)!
	assert handle.transaction_add()!.len == 0
	assert pkg.reason == .depend
	new := extra.get_pkg('app') or { return error('new package missing') }
	handle.add_package(new)!
	handle.add_package(new)!
	assert handle.transaction_add()!.len == 1
	if _ := handle.add_package(pkg) {
		assert false
	}
	assert handle.errno() == .trans_dup_target
	mut local := handle.local_database()!
	installed := local.get_pkg('app') or { return error('local package missing') }
	if _ := handle.add_package(installed) {
		assert false
	}
	assert handle.errno() == .wrong_args
	if _ := handle.add_package(unsafe { nil }) {
		assert false
	}
	assert handle.errno() == .wrong_args
	handle.release_transaction()!
	if _ := handle.add_package(pkg) {
		assert false
	}
	assert handle.errno() == .trans_null
}

fn test_upgrade_replacements_preserve_reasons_and_victims() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-upgrade-replacements-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	for name in ['old-a', 'old-b'] {
		os.mkdir_all(os.join_path(dir, 'local', '${name}-1-1'))!
		os.write_file(os.join_path(dir, 'local', '${name}-1-1', 'desc'), '%REASON%\n${if name == 'old-a' {
			1
		} else {
			0
		}}\n\n')!
		os.write_file(os.join_path(dir, 'local', '${name}-1-1', 'files'), '')!
	}
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
	archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), [install_entry('new', '1-1', '%REPLACES%\nold-a\nold-b\n\n')], false)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	handle.register_syncdb('core', 0)!
	mut answers := &InstallAnswers{ replace: true }
	handle.set_dependency_questions(DependencyQuestions{ context: answers, replace_package: install_replace })!
	handle.start_transaction(.nolock)!
	handle.plan_system_upgrade(false)!
	assert handle.transaction_add()!.map(it.name) == ['new']
	assert handle.transaction_add()![0].reason == .explicit
	assert handle.prepare_transaction()!.success
	mut victims := handle.transaction_remove()!.map(it.name)
	victims.sort()
	assert victims == ['old-a', 'old-b']
	assert answers.questions == ['replace:old-a:new:core', 'replace:old-b:new:core']
	handle.release_transaction()!
}
