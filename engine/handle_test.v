module engine

import nspkg.tests.archivefixtures
import os

fn test_handle_rejects_invalid_paths_and_local_versions() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-handle-invalid-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'local'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut empty := initialize('/', dir)!
	empty.release()!
	assert os.read_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'))! == '9\n'
	for version in ['8\n', 'invalid', ''] {
		os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), version)!
		initialize('/', dir) or {
			assert err.code() == int(Errno.db_version)
			continue
		}
		assert false, 'invalid local version was accepted'
	}
	for root in ['', os.join_path(dir, 'missing')] {
		initialize(root, dir) or {
			assert err.code() == int(Errno.not_a_dir)
			continue
		}
		assert false, 'invalid root was accepted'
	}
}

fn accept_database_signature(mut handle Handle, path string, identifier string, level u32) ! {
	assert level == 1024
	assert os.is_file(path)
	handle.opts.strings[.logfile] = path
}

fn reject_database_signature(mut handle Handle, path string, identifier string, level u32) ! {
	assert handle.root != ''
	assert level == 1024
	return error('fixture rejected: ${path}')
}

fn test_database_signature_gate_and_cached_failure() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-handle-signatures-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	path := os.join_path(dir, 'sync', 'core.db')
	archivefixtures.write(path, [archivefixtures.Entry{ name: 'foo-1-1/desc', text: '%DESC%\nFoo\n\n' }], false)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	handle.verify_database = reject_database_signature
	mut db := handle.register_syncdb('core', 1024)!
	assert handle.errno() == .db_invalid_sig
	if _ := db.package_cache() {
		assert false, 'a rejected database must not expose packages'
	}
	handle.verify_database = accept_database_signature
	if _ := db.get_valid() {
		assert false, 'a cached invalid database requires invalidation'
	}
	db.invalidate()!
	assert db.get_valid()!
	assert handle.string_option(.logfile)! == path
	assert db.package_cache()!.map(it.name) == ['foo']
}

fn test_handle_initialization_options_and_release() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-handle-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut handle := initialize('/', dir)!
	assert handle.root == '/'
	assert handle.dbpath == os.real_path(dir) + '/'
	assert handle.lockfile == handle.dbpath + 'db.lck'
	assert handle.string_list(.hook_dirs)! == ['/usr/share/libalpm/hooks/']
	assert handle.integer_option(.parallel_downloads)! == 1
	assert os.read_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'))! == '9\n'
	assert os.stat(os.join_path(dir, 'local'))!.mode & 0o777 == 0o755
	mut local := handle.local_database()!
	assert local.package_cache()!.len == 0
	mut values := ['relative/cache', '/missing/cache/', '/missing/cache/']
	handle.set_string_list(.cache_dirs, values)!
	values[0] = 'changed'
	assert handle.string_list(.cache_dirs)! == ['relative/cache/', '/missing/cache/', '/missing/cache/']
	assert handle.remove_string_list(.cache_dirs, '/missing/cache')!
	assert handle.string_list(.cache_dirs)!.len == 2
	assert !handle.remove_string_list(.cache_dirs, 'absent')!
	handle.set_integer_option(.default_siglevel, 3075)!
	handle.set_integer_option(.local_file_siglevel, sig_use_default | 1)!
	assert handle.integer_option(.local_file_siglevel)! == 3075
	handle.set_integer_option(.default_siglevel, 1)!
	assert handle.integer_option(.local_file_siglevel)! == 1
	if _ := handle.set_integer_option(.default_siglevel, sig_use_default) {
		assert false
	}
	assert handle.errno() == .wrong_args
	if _ := handle.set_integer_option(.parallel_downloads, 0) {
		assert false
	}
	assert handle.errno() == .wrong_args
	handle.set_disable_sandbox(1)!
	assert handle.disable_sandbox()! == 2
	handle.set_integer_option(.disable_sandbox_filesystem, 0)!
	assert handle.disable_sandbox()! == 1
	handle.add_assumed(dep_from_string('virtual=2'))!
	assert handle.assumed()![0].compute_string() == 'virtual=2'
	assert handle.remove_assumed(dep_from_string('virtual=2'))!
	if _ := handle.add_assumed(dep_from_string('virtual>=2')) {
		assert false
	}
	handle.transaction_active = true
	if _ := handle.release() {
		assert false
	}
	assert handle.errno() == .trans_not_null
	if _ := handle.register_syncdb('core', 0) {
		assert false
	}
	handle.transaction_active = false
	handle.release()!
	if _ := local.package_cache() {
		assert false
	}
	if _ := handle.release() {
		assert false
	}
	assert handle.errno() == .handle_null
}

fn test_database_registration_missing_and_signature_policy() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-register-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	mut db := handle.register_syncdb('core', sig_use_default)!
	assert db.get_valid()!
	assert db.get_usage()! == 15
	if _ := db.package_cache() {
		assert false
	}
	assert handle.errno() == .db_not_found
	handle.set_string_option(.db_extension, '.files')!
	assert db.path == handle.dbpath + 'sync/core.db'
	mut other := handle.register_syncdb('extra', 0)!
	assert other.path.ends_with('extra.files')
	if _ := handle.register_syncdb('core', 0) {
		assert false
	}
	assert handle.errno() == .db_not_null
	for name in ['', 'local', 'bad/name'] {
		if _ := handle.register_syncdb(name, 0) {
			assert false
		}
	}
	db.add_server('https://example.invalid/repo///', false)!
	db.add_server('https://example.invalid/repo/', false)!
	assert db.get_servers(false)! == ['https://example.invalid/repo//', 'https://example.invalid/repo']
	assert db.remove_server('https://example.invalid/repo/', false)!
	assert !db.remove_server('absent', false)!
	archivefixtures.write(db.path, [archivefixtures.Entry{ name: 'foo-1-1/desc', text: '%DESC%\nFoo\n\n' }], false)!
	if _ := db.package_cache() {
		assert false, 'a missing database stays missing until invalidated'
	}
	db.invalidate()!
	assert db.package_cache()!.len == 1
	mut pkg := db.get_pkg('foo') or { return error('missing native package') }
	assert voidptr(pkg.owner_handle()!) == voidptr(handle)
	assert voidptr(pkg.owner_database()!) == voidptr(db)
	if _ := db.get_pkg('absent') {
		assert false
	}
	assert handle.errno() == .pkg_not_found
	db.invalidate()!
	handle.set_integer_option(.default_siglevel, 1024)!
	if _ := db.get_valid() {
		assert false, 'required signatures must not be silently skipped'
	}
	assert handle.errno() == .db_invalid_sig
	db.unregister()!
	if _ := db.package_cache() {
		assert false
	}
	assert handle.sync_databases()!.len == 1
	other.unregister()!
	assert handle.sync_databases()!.len == 0
}

fn test_native_search_groups_and_patterns() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-query-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'local', 'aa-1-1'))!
	os.mkdir_all(os.join_path(dir, 'local', 'zz-1-1'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
	os.write_file(os.join_path(dir, 'local', 'aa-1-1', 'desc'), '%DESC%\nDrawing application\n\n%GROUPS%\nz-group\na-group\nz-group\n\n%PROVIDES%\nvirtual=2\n\n')!
	os.write_file(os.join_path(dir, 'local', 'zz-1-1', 'desc'), '%DESC%\nDrawing library\n\n%GROUPS%\na-group\nb-group\n\n')!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	mut db := handle.local_database()!
	assert db.search(['drawing'])!.map(it.name) == ['aa', 'zz']
	assert db.search(['drawing', 'application'])!.map(it.name) == ['aa']
	assert db.search(['^VIRTUAL$'])!.map(it.name) == ['aa']
	assert db.search(['b-group'])!.map(it.name) == ['zz']
	assert db.search([])!.len == 0
	if _ := db.search(['[']) {
		assert false
	}
	assert handle.errno() == .invalid_regex
	db.set_usage(1)!
	assert db.search(['['])!.len == 0
	db.set_usage(15)!
	groups := db.group_cache()!
	assert groups.map(it.name) == ['z-group', 'a-group', 'z-group', 'b-group']
	assert groups[1].packages.map(it.name) == ['aa', 'zz']
	mut aa := db.get_pkg('aa') or { return error('aa missing') }
	handle.add_string_list(.ignore_groups, 'z-*')!
	assert handle.should_ignore(mut aa)!
	assert match_patterns(['etc/*', '!etc/allowed'], 'etc/allowed') == 1
	assert match_patterns(['etc/*', '!etc/allowed', 'etc/allowed'], 'etc/allowed') == 0
	assert match_patterns(['\\!literal'], '!literal') == 0
	partial := '!literal-extra'.substr_unsafe(0, 8)
	assert match_patterns([partial], 'literal') == 1
	assert match_patterns([], 'anything') == -1
}
