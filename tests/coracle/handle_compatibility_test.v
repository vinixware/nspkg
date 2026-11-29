module coracle

import nspkg.engine
import nspkg.tests.archivefixtures
import os

fn handle_test_list(values []string) &List {
	mut list := &List(unsafe { nil })
	for value in values {
		assert (&list).append_strdup(value) != unsafe { nil }
	}
	return list
}

fn test_native_handle_options_match_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-options-parity-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut native := engine.initialize('/', dir)!
	defer { native.release() or { eprintln(err) } }
	old := initialize('/', dir)!
	defer { old.release() or { eprintln(err) } }
	assert native.root == old.option_get_root()
	assert native.dbpath == old.option_get_dbpath()
	assert native.lockfile == old.option_get_lockfile()
	mut initial_hooks := old.option_get_hookdirs() or { return error('missing hooks') }
	assert native.string_list(.hook_dirs)! == initial_hooks.strs()
	assert native.string_list(.cache_dirs)! == old.option_get_cachedirs().strs()
	assert native.integer_option(.parallel_downloads)! == old.option_get_parallel_downloads()
	assert native.string_option(.db_extension)! == old.option_get_dbext()
	for option in [engine.StringListOption.cache_dirs, .hook_dirs, .no_upgrade, .no_extract,
		.ignore_packages, .ignore_groups, .overwrite_files, .architectures] {
		values := ['relative', '/absolute/', '/absolute/']
		input := handle_test_list(values)
		defer {
			input.free_inner(C.free)
			input.free()
		}
		native.set_string_list(option, values)!
		match option {
			.cache_dirs { old.option_set_cachedirs(input)! }
			.hook_dirs { old.option_set_hookdirs(input)! }
			.no_upgrade { old.option_set_noupgrades(input)! }
			.no_extract { old.option_set_no_extracts(input)! }
			.ignore_packages { old.option_set_ignore_pkgs(input)! }
			.ignore_groups { old.option_set_ignore_groups(input)! }
			.overwrite_files { old.option_set_overwrite_files(input)! }
			.architectures { old.option_set_architectures(input)! }
		}
		assert native.remove_string_list(option, 'relative')!
		match option {
			.cache_dirs { old.option_remove_cachedir('relative')! }
			.hook_dirs { old.option_remove_hookdir('relative')! }
			.no_upgrade { old.option_remove_noupgrade('relative')! }
			.no_extract { old.option_remove_no_extract('relative')! }
			.ignore_packages { old.option_remove_ignore_pkg('relative')! }
			.ignore_groups { old.option_remove_ignore_group('relative')! }
			.overwrite_files { old.option_remove_overwrite_file('relative')! }
			.architectures { old.option_remove_architecture('relative')! }
		}
		actual := match option {
			.cache_dirs { old.option_get_cachedirs().strs() }
			.hook_dirs {
				mut list := old.option_get_hookdirs() or { return error('missing hooks') }
				list.strs()
			}
			.no_upgrade { old.option_get_noupgrades().strs() }
			.no_extract { old.option_get_no_extracts().strs() }
			.ignore_packages { old.option_get_ignore_pkgs().strs() }
			.ignore_groups { old.option_get_ignore_groups().strs() }
			.overwrite_files { old.option_get_overwrite_files().strs() }
			.architectures {
				mut list := old.option_get_architectures() or { return error('missing architectures') }
				list.strs()
			}
		}
		assert native.string_list(option)! == actual, option.str()
	}
	for level in [0, 1, 3075] {
		native.set_integer_option(.default_siglevel, level)!
		old.option_set_default_siglevel(SigLevel.from(level)!)!
		for file_level in [0, 1, int(engine.sig_use_default), int(engine.sig_use_default | 1)] {
			native.set_integer_option(.local_file_siglevel, file_level)!
			native.set_integer_option(.remote_file_siglevel, file_level)!
			old.option_set_local_file_siglevel(SigLevel.from(file_level)!)!
			old.option_set_remote_file_siglevel(SigLevel.from(file_level)!)!
			assert native.integer_option(.local_file_siglevel)! == int(old.option_get_local_file_siglevel()?)
			assert native.integer_option(.remote_file_siglevel)! == int(old.option_get_remote_file_siglevel()?)
		}
	}
	for value in [0, 1, 2] {
		native.set_disable_sandbox(u16(value))!
		old.option_set_disable_sandbox(u16(value))!
		expected := int(C.oracle_alpm_option_get_disable_sandbox_filesystem(old) != 0) + int(C.oracle_alpm_option_get_disable_sandbox_syscalls(old) != 0)
		assert native.disable_sandbox()! == expected
		assert old.option_get_disable_sandbox() == (expected != 0)
		assert old.option_get_disable_sandbox_filesystem() == (value != 0)
		assert old.option_get_disable_sandbox_syscalls() == (value != 0)
		old.option_set_checkspace(value)!
		native.set_integer_option(.check_space, value)!
		assert old.option_get_checkspace() == (native.integer_option(.check_space)! != 0)
		old.option_set_usesyslog(value)!
		native.set_integer_option(.use_syslog, value)!
		assert old.option_get_usesyslog() == (native.integer_option(.use_syslog)! != 0)
		old.option_set_disable_dl_timeout(u16(value))!
		native.set_integer_option(.disable_download_timeout, value)!
		assert old.option_get_disable_dl_timeout() == (native.integer_option(.disable_download_timeout)! != 0)
	}
	for value in [1, 7] {
		native.set_integer_option(.parallel_downloads, value)!
		old.option_set_parallel_downloads(u32(value))!
		assert native.integer_option(.parallel_downloads)! == old.option_get_parallel_downloads()
	}
	for path in ['relative/gpg', '/absolute/gpg/'] {
		native.set_string_option(.gpgdir, path)!
		old.option_set_gpgdir(path)!
		assert native.string_option(.gpgdir)! == old.option_get_gpgdir()
	}
	dependency := dep_from_string('assumed=2')
	defer { dependency.free() }
	native.add_assumed(engine.dep_from_string('assumed=2'))!
	old.option_add_assumeinstalled(dependency)!
	assert native.remove_assumed(engine.dep_from_string('assumed=2'))!
	old.option_remove_assumeinstalled(dependency)!
	assert native.assumed()!.len == 0
}

fn test_native_database_queries_match_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-handle-query-parity-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'local', 'aa-1-1'))!
	os.mkdir_all(os.join_path(dir, 'local', 'zz-1-1'))!
	os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
	os.write_file(os.join_path(dir, 'local', 'aa-1-1', 'desc'), '%DESC%\nDrawing application\n\n%GROUPS%\nz-group\na-group\nz-group\n\n%PROVIDES%\nvirtual=2\n\n')!
	os.write_file(os.join_path(dir, 'local', 'zz-1-1', 'desc'), '%DESC%\nDrawing library\n\n%GROUPS%\na-group\nb-group\n\n')!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut native := engine.initialize('/', dir)!
	defer { native.release() or { eprintln(err) } }
	mut db := native.local_database()!
	old := initialize('/', dir)!
	defer { old.release() or { eprintln(err) } }
	refdb := old.get_localdb()!
	for terms in [['drawing'], ['drawing', 'application'], ['^VIRTUAL$'], ['b-group'], ['^aa$'],
		['missing'], []string{}] {
		input := handle_test_list(terms)
		results := refdb.search(input)!
		assert db.search(terms)!.map(it.name) == results.pkgs().map(it.get_name()), terms.str()
		results.free()
		input.free_inner(C.free)
		input.free()
	}
	patterns := ['etc/*', '!etc/allowed', '\\!literal']
	native.set_string_list(.no_extract, patterns)!
	input := handle_test_list(patterns)
	old.option_set_no_extracts(input)!
	for path in ['etc/file', 'etc/allowed', '!literal', 'usr/file'] {
		assert native.match_option(.no_extract, path)! == C.oracle_alpm_option_match_noextract(old, path.str)
	}
	input.free_inner(C.free)
	input.free()
	groups := db.group_cache()!
	mut reference := refdb.get_groupcache() or { return error('missing C group cache') }
	for group in groups {
		assert reference != unsafe { nil }
		other := reference.get_group() or { return error('missing C group') }
		assert group.name == other.get_name()
		assert group.packages.map(it.name) == other.packages.pkgs().map(it.get_name())
		reference = reference.next
	}
	assert reference == unsafe { nil }
	assert db.get_pkg('absent') == none
	assert refdb.get_pkg('absent') == none
	assert int(native.errno()) == int(old.errno())
}

fn test_native_registration_and_error_names_match_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-register-parity-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut native := engine.initialize('/', dir)!
	defer { native.release() or { eprintln(err) } }
	old := initialize('/', dir)!
	defer { old.release() or { eprintln(err) } }
	mut db := native.register_syncdb('core', 0)!
	refdb := old.register_syncdb('core', 0)!
	assert db.get_valid()! == refdb.get_valid()!
	assert db.get_usage()! == u32(refdb.get_usage()?)
	for server in ['https://example.invalid/a///', 'https://example.invalid/b/'] {
		db.add_server(server, false)!
		refdb.add_server(server)!
	}
	assert db.get_servers(false)! == refdb.get_servers().strs()
	for name in ['', 'local', 'core', 'bad/name'] {
		if _ := native.register_syncdb(name, 0) {
			assert false
		}
		want := native.errno()
		if _ := old.register_syncdb(name, 0) {
			assert false
		}
		assert int(want) == int(old.errno())
	}
	archivefixtures.write(db.path, [archivefixtures.Entry{ name: 'foo-1-1/desc', text: '%DESC%\nFoo\n\n' }], false)!
	if _ := db.package_cache() {
		assert false
	}
	assert refdb.get_pkgcache() == none
	assert int(native.errno()) == int(old.errno())
	assert db.get_pkg('foo') == none
	assert refdb.get_pkg('foo') == none
	assert int(native.errno()) == int(old.errno())
	assert db.get_group('') == none
	assert refdb.get_group('') == none
	assert int(native.errno()) == int(old.errno())
	for code in 0 .. int(Errno.missing_capability_signatures) + 1 {
		kind := unsafe { engine.Errno(code) }
		assert kind.strerror() == unsafe { Errno(code) }.strerror(), code.str()
	}
}
