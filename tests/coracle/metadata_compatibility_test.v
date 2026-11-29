module coracle

import nspkg.engine
import os

fn metadata_test_fixture(dbpath string) !string {
	local := os.join_path(dbpath, 'local')
	os.mkdir_all(local)!
	os.write_file(os.join_path(local, 'ALPM_DB_VERSION'), '9\n')!
	entry := os.join_path(local, 'widget-2:1.2.3-4')
	os.mkdir_all(entry)!
	for name in ['desc', 'files'] {
		text := os.read_file(os.join_path(@VMODROOT, 'tests', 'fixtures', 'local_${name}'))!
		os.write_file(os.join_path(entry, name), text)!
	}
	os.write_file(os.join_path(entry, 'install'), '')!
	return local
}

fn test_native_local_metadata_matches_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-metadata-parity-${os.getpid()}')
	local := metadata_test_fixture(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	native := engine.read_local_database(local)!
	mut pkg := native.get_pkg('widget') or { return error('native package missing') }
	pkg.load_description()!
	pkg.load_files()!
	pkg.load_scriptlet()!
	handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	db := handle.get_localdb()!
	old := db.get_pkg('widget') or { return error('C package missing') }
	assert pkg.name == old.get_name()
	assert pkg.version == old.get_version()
	assert pkg.base == old.get_base()
	assert pkg.desc == old.get_desc()
	assert pkg.url == old.get_url()
	assert pkg.architecture == old.get_arch()
	assert pkg.packager == old.get_packager()
	assert pkg.filename == old.get_filename()
	assert pkg.size == old.get_size()
	assert pkg.isize == old.get_isize()
	assert pkg.build_date == i64(old.get_build_date())
	assert pkg.install_date == i64(old.get_install_date())
	assert int(pkg.reason) == int(old.get_reason())
	assert int(pkg.origin) == int(old.get_origin())
	assert int(pkg.validation) == int(old.get_validation())
	assert pkg.scriptlet == old.has_scriptlet()
	assert pkg.groups == old.get_groups().strs()
	assert pkg.licenses == old.get_licenses().strs()
	assert pkg.files.map(it.name) == old.get_files().names()
	for dependencies, reference in {
		'DEPENDS':      old.get_depends()
		'OPTDEPENDS':   old.get_opt_depends()
		'MAKEDEPENDS':  old.get_make_depends()
		'CHECKDEPENDS': old.get_check_depends()
		'PROVIDES':     old.get_provides()
		'CONFLICTS':    old.get_conflicts()
		'REPLACES':     old.get_replaces()
	} {
		items := match dependencies {
			'DEPENDS' { pkg.depends }
			'OPTDEPENDS' { pkg.optdepends }
			'MAKEDEPENDS' { pkg.makedepends }
			'CHECKDEPENDS' { pkg.checkdepends }
			'PROVIDES' { pkg.provides }
			'CONFLICTS' { pkg.conflicts }
			else { pkg.replaces }
		}
		mut cursor := unsafe { reference }
		for dependency in items {
			assert cursor != unsafe { nil }
			parsed := cursor.get_depend() or { return error('missing C dependency') }
			assert dependency.name() == parsed.get_name()
			assert dependency.version() == parsed.get_version()
			assert dependency.desc() == parsed.get_desc()
			assert int(dependency.mod) == int(parsed.mod)
			cursor = cursor.next
		}
		assert cursor == unsafe { nil }
	}
	mut backups := old.get_backup()
	for backup in pkg.backup {
		assert backups != unsafe { nil }
		item := backups.get_backup() or { return error('missing C backup') }
		assert backup.name == item.get_name()
		assert backup.hash == item.get_hash()
		assert backup.has_hash == (item.hash != unsafe { nil })
		backups = backups.next
	}
	assert backups == unsafe { nil }
	mut xdata := old.get_xdata()
	for field in pkg.xdata {
		assert xdata != unsafe { nil }
		item := unsafe { &PkgXdata(xdata.data) }
		assert field.name == cstring_to_vstring_or_none(item.name)
		assert field.value == cstring_to_vstring_or_none(item.value)
		xdata = xdata.next
	}
	assert xdata == unsafe { nil }
	one := (&List(unsafe { nil })).add(old)
	defer { one.free() }
	for spec in ['widget', 'widget>=2:1.2', 'widget=3:1-1', 'widget=', 'virtual-widget',
		'virtual-widget=2:1.2.3-4', 'virtual-widget>2:1.2.3-4', 'missing'] {
		dependency := dep_from_string(spec)
		found := if _ := one.find_satisfier(spec) { true } else { false }
		assert pkg.satisfies(engine.dep_from_string(spec)) == found, spec
		assert old.satisfies(dependency) == found, spec
		dependency.free()
	}
}

fn test_numeric_metadata_matches_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-numeric-parity-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	for index, value in ['0', '1', '001', '-1', '+1', ' 42', '42 ', '42\r', '1_0', '9223372036854775807',
		'9223372036854775808', '-9223372036854775808', '-9223372036854775809', '18446744073709551615',
		'18446744073709551616', 'garbage'] {
		base := os.join_path(dir, index.str())
		entry := os.join_path(base, 'local', 'foo-1-1')
		os.mkdir_all(entry)!
		os.write_file(os.join_path(base, 'local', 'ALPM_DB_VERSION'), '9\n')!
		os.write_file(os.join_path(entry, 'desc'), '%NAME%\nfoo\n\n%VERSION%\n1-1\n\n%BUILDDATE%\n${value}\n\n%SIZE%\n${value}\n\n%REASON%\n${value}\n\n')!
		native := engine.read_local_database(os.join_path(base, 'local'))!
		mut pkg := native.get_pkg('foo') or { return error('missing native numeric package') }
		pkg.load_description()!
		handle := initialize('/', base)!
		db := handle.get_localdb()!
		old := db.get_pkg('foo') or { return error('missing C numeric package') }
		assert pkg.build_date == i64(old.get_build_date()), value
		assert pkg.isize == old.get_isize(), value
		assert int(pkg.reason) == int(old.get_reason()), value
		handle.release()!
	}
}
