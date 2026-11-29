module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import os

struct SizeGetterOutcome {
	first         i64
	size          i64
	code          int
	repeated      i64
	repeated_code int
}

fn size_getter_fixture(root string, origin string, cached string) ! {
	for directory in ['db/sync', 'db/local/app-1-1', 'cache'] {
		os.mkdir_all(os.join_path(root, directory))!
	}
	os.write_file(os.join_path(root, 'db/local/ALPM_DB_VERSION'), '9\n')!
	desc := '%NAME%\napp\n\n%VERSION%\n1-1\n\n'
	os.write_file(os.join_path(root, 'db/local/app-1-1/desc'), desc)!
	filename := if origin == 'sync-missing' {
		''
	} else if origin == 'sync-empty' {
		'%FILENAME%\n\n'
	} else {
		'%FILENAME%\nentry.pkg.tar\n\n'
	}
	archivefixtures.write(os.join_path(root, 'db/sync/core.db'), [archivefixtures.Entry{
		name: 'app-1-1/desc'
		text: desc + filename + '%CSIZE%\n100\n\n'
	}], false)!
	archivefixtures.write(os.join_path(root, 'entry.pkg.tar'), [archivefixtures.Entry{
		name: '.PKGINFO'
		text: 'pkgname = app\npkgver = 1-1\n'
	}], false)!
	path := if origin == 'sync-empty' {
		os.join_path(root, 'cache') + '/'
	} else {
		os.join_path(root, 'cache', 'entry.pkg.tar')
	}
	if cached == 'whole' && origin != 'sync-empty' { os.write_file(path, 'cached')! }
	if cached == 'partial' { os.write_file_array(path + '.part', []u8{len: 15})! }
}

fn size_getter_reference(root string, origin string, memoized bool, prior bool) !SizeGetterOutcome {
	handle := initialize('/', os.join_path(root, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	handle.option_add_cachedir(os.join_path(root, 'cache'))!
	mut pkg := &Package(unsafe { nil })
	if origin == 'archive' {
		pkg = handle.pkg_load(os.join_path(root, 'entry.pkg.tar'), 0, 0)!
		defer { pkg.free_pkg() or { eprintln(err) } }
	} else {
		db := if origin == 'local' {
			handle.get_localdb()!
		} else {
			handle.register_syncdb('core', 0)!
		}
		pkg = db.get_pkg('app') or { return error('missing C package') }
	}
	first := if memoized { pkg.download_size() } else { i64(-999) }
	handle.option_set_parallel_downloads(1)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
		assert int(handle.errno()) == 6
	}
	size := pkg.download_size()
	code := int(handle.errno())
	repeated := pkg.download_size()
	return SizeGetterOutcome{ first: first, size: size, code: code, repeated: repeated, repeated_code: int(handle.errno()) }
}

fn size_getter_core(root string, origin string, memoized bool, prior bool) !SizeGetterOutcome {
	mut handle := engine.initialize('/', os.join_path(root, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	handle.add_string_list(.cache_dirs, os.join_path(root, 'cache'))!
	mut pkg := &engine.Package(unsafe { nil })
	if origin == 'archive' {
		pkg = handle.load_package(os.join_path(root, 'entry.pkg.tar'), false, 0)!
	} else {
		mut db := if origin == 'local' {
			handle.local_database()!
		} else {
			handle.register_syncdb('core', 0)!
		}
		pkg = db.get_pkg('app') or { return error('missing core package') }
	}
	first := if memoized { handle.package_download_size_value(mut pkg)! } else { i64(-999) }
	handle.set_integer_option(.parallel_downloads, 1)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
		assert int(handle.errno()) == 6
	}
	size := handle.package_download_size_value(mut pkg)!
	code := int(handle.errno())
	repeated := handle.package_download_size_value(mut pkg)!
	return SizeGetterOutcome{ first: first, size: size, code: code, repeated: repeated, repeated_code: int(handle.errno()) }
}

fn size_getter_public(root string, origin string, memoized bool, prior bool) !SizeGetterOutcome {
	handle := facade.initialize('/', os.join_path(root, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	handle.option_add_cachedir(os.join_path(root, 'cache'))!
	mut pkg := &facade.Package(unsafe { nil })
	if origin == 'archive' {
		pkg = handle.pkg_load(os.join_path(root, 'entry.pkg.tar'), 0, 0)!
		defer { pkg.free_pkg() or { eprintln(err) } }
	} else {
		db := if origin == 'local' {
			handle.get_localdb()!
		} else {
			handle.register_syncdb('core', 0)!
		}
		pkg = db.get_pkg('app') or { return error('missing public package') }
	}
	first := if memoized { pkg.download_size() } else { i64(-999) }
	handle.option_set_parallel_downloads(1)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
		assert int(handle.errno()) == 6
	}
	size := pkg.download_size()
	code := int(handle.errno())
	repeated := pkg.download_size()
	return SizeGetterOutcome{ first: first, size: size, code: code, repeated: repeated, repeated_code: int(handle.errno()) }
}

fn test_download_size_values_and_error_state_match_c_for_every_origin() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-download-size-state-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for origin in ['sync', 'sync-empty', 'sync-missing', 'local', 'archive'] {
		for cached in ['none', 'whole', 'partial'] {
			if origin in ['local', 'archive'] && cached != 'none' { continue }
			for memoized in [false, true] {
				for prior in [false, true] {
					context := '${origin}/${cached}/${memoized}/${prior}'
					mut expected := SizeGetterOutcome{}
					for backend in ['reference', 'core', 'public'] {
						root := os.join_path(base, context, backend)
						size_getter_fixture(root, origin, cached)!
						result := match backend {
							'reference' { size_getter_reference(root, origin, memoized, prior)! }
							'core' { size_getter_core(root, origin, memoized, prior)! }
							else { size_getter_public(root, origin, memoized, prior)! }
						}
						if backend == 'reference' {
							expected = result
						} else {
							assert result == expected, '${context}/${backend}: ${result} != ${expected}'
						}
						assert result.repeated == result.size, context
						assert result.repeated_code == result.code, context
					}
				}
			}
		}
	}
}

fn test_download_size_rejects_a_null_package_and_released_handle() ! {
	missing := &facade.Package(unsafe { nil })
	assert missing.download_size() == -1
	base := os.join_path(os.vtmp_dir(), 'alpm-download-size-guards-${os.getpid()}')
	size_getter_fixture(base, 'sync', 'none')!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	handle := facade.initialize('/', os.join_path(base, 'db'))!
	db := handle.register_syncdb('core', 0)!
	pkg := db.get_pkg('app') or { return error('missing public package') }
	assert pkg.download_size() == 100
	handle.release()!
	assert pkg.download_size() == -1
	assert int(handle.errno()) == int(facade.Errno.handle_null)
}
