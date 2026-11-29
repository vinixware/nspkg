module engine

import os

fn test_local_database_lazy_loading() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-local-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	os.write_file(os.join_path(dir, 'ALPM_DB_VERSION'), '9\n')!
	entry := os.join_path(dir, 'widget-2:1.2.3-4')
	os.mkdir_all(entry)!
	os.mkdir_all(os.join_path(dir, 'z-broken-1-1'))!
	os.mkdir_all(os.join_path(dir, 'invalid'))!
	os.write_file(os.join_path(entry, 'desc'), os.read_file(os.join_path(@VMODROOT, 'tests', 'fixtures', 'local_desc'))!)!
	os.write_file(os.join_path(entry, 'files'), os.read_file(os.join_path(@VMODROOT, 'tests', 'fixtures', 'local_files'))!)!
	os.write_file(os.join_path(entry, 'install'), '')!
	db := read_local_database(dir)!
	assert db.packages.map(it.name) == ['widget', 'z-broken']
	assert db.diagnostics.len == 1
	assert db.get_pkg('missing') == none
	mut pkg := db.get_pkg('widget') or { return error('missing widget') }
	assert !pkg.desc_loaded
	assert !pkg.files_loaded
	pkg.load_description()!
	pkg.load_files()!
	pkg.load_scriptlet()!
	assert pkg.desc == 'Widget package with preserved spaces  '
	assert pkg.reason == .depend
	assert pkg.validation == 13
	assert pkg.scriptlet
	assert pkg.files.map(it.name) == ['etc/widget.conf', 'usr/', 'usr/bin/', 'usr/bin/widget']
	assert pkg.find_file('usr/bin/widget')?.name == 'usr/bin/widget'
	assert pkg.find_file('/usr/bin/widget') == none
	assert pkg.find_file('usr') == none
	assert pkg.backup == [PackageBackup{'etc/widget.conf', 'abc123', true},
		PackageBackup{ name: 'etc/other.conf' }, PackageBackup{'etc/empty.conf', '', true}]
	assert pkg.xdata[1] == PackageXdata{'buildstamp', 'a=b'}
	assert pkg.diagnostics == ['unknown metadata key: %FUTURE_KEY%']
	// loaded sections are cached; loading a different section can still fail.
	os.rm(os.join_path(entry, 'desc'))!
	pkg.load_description()!
	mut broken := db.get_pkg('z-broken') or { return error('missing broken package') }
	if _ := broken.load_description() {
		assert false
	}
	os.write_file(os.join_path(dir, 'z-broken-1-1', 'desc'), '%DESC%\nrepaired\n\n')!
	if _ := broken.load_description() {
		assert false, 'an earlier load error must remain sticky'
	}
	if _ := broken.load_files() {
		assert false
	}
}

fn test_database_entry_names_and_versions() ! {
	for entry in ['foo-bar-2:1.0-3', 'foo-bar-2:1.0-3/', 'foo-bar-2:1.0-3/desc'] {
		name, value := split_package_entry(entry)!
		assert name == 'foo-bar'
		assert value == '2:1.0-3'
	}
	for entry in ['', 'foo', 'foo-1', '-foo-1', '/foo-1-1', '--'] {
		if _, _ := split_package_entry(entry) {
			assert false, 'accepted ${entry}'
		}
	}
	dir := os.join_path(os.vtmp_dir(), 'native-version-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	for text in ['9\n', '  +9 trailing input'] {
		os.write_file(os.join_path(dir, 'ALPM_DB_VERSION'), text)!
		assert read_local_database(dir)!.packages.len == 0
	}
	for text in ['8\n', '10\n', '', 'x', '18446744073709551616'] {
		os.write_file(os.join_path(dir, 'ALPM_DB_VERSION'), text)!
		if _ := read_local_database(dir) {
			assert false, 'accepted version ${text}'
		}
	}
}

fn test_sync_metadata_requires_list_terminators() ! {
	mut pkg := Package{ name: 'foo', version: '1-1', origin: .sync_db }
	pkg.parse_db_metadata('%FILENAME%\nfoo-1-1-any.pkg.tar.zst\n\n%CSIZE%\n42\n\n')!
	assert pkg.filename == 'foo-1-1-any.pkg.tar.zst'
	assert pkg.size == 42
	if _ := pkg.parse_db_metadata('%DEPENDS%\nbar\n') {
		assert false
	}
	if _ := pkg.parse_db_metadata('%FILENAME%\n../evil\n\n') {
		assert false
	}
	if _ := pkg.parse_db_metadata('%DATA%\ninvalid\n\n') {
		assert false
	}
}
