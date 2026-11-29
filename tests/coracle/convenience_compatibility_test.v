module coracle

import nspkg as facade
import nspkg.tests.archivefixtures
import os

fn convenience_entry(name string, version string, fields string) archivefixtures.Entry {
	return archivefixtures.Entry{
		name: '${name}-${version}/desc'
		text: '%NAME%\n${name}\n\n%VERSION%\n${version}\n\n' + fields
	}
}

fn convenience_fixture(root string, variant string) ! {
	os.mkdir_all(os.join_path(root, 'local'))!
	os.mkdir_all(os.join_path(root, 'sync'))!
	os.write_file(os.join_path(root, 'local', 'ALPM_DB_VERSION'), '9\n')!
	dependency := '%REASON%\n1\n\n'
	for entry in [
		convenience_entry('app', '1-1', '%DEPENDS%\nvirtual>=1\n\n%OPTDEPENDS%\noptional: integration\n\n'),
		convenience_entry('engine', '1-1', dependency + '%PROVIDES%\nvirtual=1\n\n%DEPENDS%\ndeep>=1\n\n'),
		convenience_entry('deep', '1-1', dependency + '%DEPENDS%\nengine>=1\n\n'),
		convenience_entry('leaf', '1-1', dependency + '%DEPENDS%\nhelper\n\n'),
		convenience_entry('helper', '1-1', dependency),
		convenience_entry('optconsumer', '1-1', '%OPTDEPENDS%\nhelper: integration\n\n'),
		convenience_entry('orphan', '1-1', dependency),
		convenience_entry('optional', '1-1', dependency),
		convenience_entry('cyclea', '1-1', dependency + '%DEPENDS%\ncycleb\n\n'),
		convenience_entry('cycleb', '1-1', dependency + '%DEPENDS%\ncyclea\n\n'),
		convenience_entry('legacy', '1-1', dependency),
		convenience_entry('client', '1-1', '%DEPENDS%\nlegacy=1-1\n\n'),
		convenience_entry('addon', '1-1', '%DEPENDS%\nclient=1-1\n\n'),
	] {
		path := os.join_path(root, 'local', entry.name)
		os.mkdir_all(os.dir(path))!
		os.write_file(path, entry.text)!
	}
	mut entries := [
		convenience_entry('app', '2-1', '%DEPENDS%\nvirtual>=2\nmissing\n\n'),
		convenience_entry('engine', '2-1', '%PROVIDES%\nvirtual=2\n\n%DEPENDS%\ndeep>=2\n\n'),
		convenience_entry('deep', '2-1', '%DEPENDS%\nengine>=2\n\n'),
		convenience_entry('legacy', '2-1', ''),
		convenience_entry('addon', '2-1', '%DEPENDS%\nclient>=2\n\n'),
	]
	if variant != 'missing' {
		constraint := if variant == 'stale' { 'legacy=1-1' } else { 'legacy>=2' }
		entries << convenience_entry('client', '2-1', '%DEPENDS%\n${constraint}\n\n')
	}
	archivefixtures.write(os.join_path(root, 'sync', 'core.db'), entries, false)!
}

fn compare_convenience_packages(actual []&facade.Package, expected []&Package) {
	assert actual.map(it.get_name() + ':' + it.get_version()) == expected.map(it.get_name() + ':' + it.get_version())
}

fn test_convenience_dependency_walks_and_orphans_match_original_facade() ! {
	root := os.join_path(os.vtmp_dir(), 'alpm-convenience-${os.getpid()}')
	convenience_fixture(root, 'good')!
	defer { os.rmdir_all(root) or { eprintln(err) } }
	old := initialize('/', root)!
	defer { old.release() or { eprintln(err) } }
	public := facade.initialize('/', root)!
	defer { public.release() or { eprintln(err) } }
	old.register_syncdb('core', 0)!
	public.register_syncdb('core', 0)!
	old_local := old.get_localdb()!
	public_local := public.get_localdb()!
	mut installed := old_local.get_pkgcache() or { return error('missing C cache') }
	mut public_installed := public_local.get_pkgcache() or { return error('missing native cache') }
	mut dbs := old.get_syncdbs()!
	mut public_dbs := public.get_syncdbs()!
	for target in ['app', 'local/app', 'core/app', 'unknown/app', 'local/', 'core/', 'core/local/app',
		'core/app\x00suffix', '/app'] {
		assert public.strip_db_prefix(target) == old.strip_db_prefix(target)
	}
	for dep in ['virtual>=1', 'virtual>=2', 'virtual>2', 'engine', 'deep>=2', 'missing',
		'virtual>=1\x00suffix'] {
		mut expected := []&Package{}
		if pkg := old.resolve_dep(installed, dbs, dep) { expected << pkg }
		mut actual := []&facade.Package{}
		if pkg := public.resolve_dep(public_installed, public_dbs, dep) { actual << pkg }
		assert int(public.errno()) == int(old.errno()), dep
		compare_convenience_packages(actual, expected)
		if dep == 'virtual>=1' {
			assert actual[0].get_version() == '1-1'
		}
		if dep == 'virtual>=2' {
			assert actual[0].get_version() == '2-1'
		}
	}
	mut reference_orphans := []string{}
	mut native_orphans := []string{}
	for pkg in installed.pkgs() {
		if pkg.is_unrequired() { reference_orphans << pkg.get_name() }
	}
	for pkg in public_installed.pkgs() {
		if pkg.is_unrequired() { native_orphans << pkg.get_name() }
	}
	assert native_orphans == reference_orphans
	assert native_orphans.sorted() == ['leaf', 'orphan']
	for names in [[]string{}, ['leaf'], ['app', 'optconsumer', 'leaf'], ['cyclea'], ['leaf', 'leaf']] {
		mut seed := []&Package{}
		mut public_seed := []&facade.Package{}
		for name in names {
			pkg := old.find_local_pkg(name) or { return error('missing C ${name}') }
			public_pkg := public.find_local_pkg(name) or { return error('missing native ${name}') }
			seed << pkg
			public_seed << public_pkg
		}
		expected := old.unneeded_closure(seed)
		actual := public.unneeded_closure(public_seed)
		assert int(public.errno()) == int(old.errno())
		compare_convenience_packages(actual, expected)
		assert actual[..names.len].map(it.get_name()) == names
		if names == ['app', 'optconsumer', 'leaf'] {
			assert actual.map(it.get_name()).sorted() == ['app', 'helper', 'leaf', 'optconsumer',
				'optional', 'orphan']
		}
		if names == ['cyclea'] {
			assert actual.any(it.get_name() == 'cycleb')
		}
	}
	for name in ['app', 'engine', 'deep'] {
		pkg := dbs.dbs()[0].get_pkg(name) or { return error('missing C target') }
		public_pkg := public_dbs.dbs()[0].get_pkg(name) or { return error('missing native target') }
		expected := old.outdated_deps(dbs, pkg)
		actual := public.outdated_deps(public_dbs, public_pkg)
		assert int(public.errno()) == int(old.errno())
		compare_convenience_packages(actual, expected)
		if name == 'app' {
			assert actual.map(it.get_name()) == ['engine', 'deep']
		}
	}
}

fn test_broken_dependents_closure_and_refusals_match_original_facade() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-broken-dependents-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for variant in ['good', 'missing', 'stale'] {
		root := os.join_path(base, variant)
		convenience_fixture(root, variant)!
		old := initialize('/', root)!
		defer { old.release() or { eprintln(err) } }
		public := facade.initialize('/', root)!
		defer { public.release() or { eprintln(err) } }
		repo := old.register_syncdb('core', 0)!
		public_repo := public.register_syncdb('core', 0)!
		dbs := old.get_syncdbs()!
		public_dbs := public.get_syncdbs()!
		target := repo.get_pkg('legacy') or { return error('missing C upgrade') }
		public_target := public_repo.get_pkg('legacy') or { return error('missing native upgrade') }
		mut expected_error := ''
		expected := old.broken_dependents([target], dbs) or {
			expected_error = err.msg()
			[]&Package{}
		}
		mut actual_error := ''
		actual := public.broken_dependents([public_target], public_dbs) or {
			actual_error = err.msg()
			[]&facade.Package{}
		}
		assert actual_error == expected_error, variant
		assert int(public.errno()) == int(old.errno()), variant
		compare_convenience_packages(actual, expected)
		if variant == 'good' {
			assert actual.map(it.get_name()).sorted() == ['addon', 'client']
		} else {
			assert actual_error.contains('client')
		}
	}
}
