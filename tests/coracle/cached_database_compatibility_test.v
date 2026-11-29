module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import os

struct CachedDatabaseTrace {
mut:
	items []string
}

fn cached_database_reference_event(context voidptr, event &Event) {
	if unsafe { event.type_ } == .database_missing {
		mut trace := unsafe { &CachedDatabaseTrace(context) }
		trace.items << 'event:missing'
	}
}

fn cached_database_public_event(context voidptr, event &facade.Event) {
	cached_database_reference_event(context, unsafe { &Event(event) })
}

fn cached_database_core_event(context voidptr, event engine.RetrievalEvent) {
	if event.kind == .database_missing {
		mut trace := unsafe { &CachedDatabaseTrace(context) }
		trace.items << 'event:missing'
	}
}

fn cached_database_bytes(text string) []u8 {
	return archivefixtures.tar_bytes([archivefixtures.Entry{
		name: 'app-1-1/desc'
		text: text
	}])
}

fn cached_database_valid_bytes() []u8 {
	return cached_database_bytes('%NAME%\napp\n\n%VERSION%\n1-1\n\n%FILENAME%\napp.pkg.tar\n\n%GROUPS%\ntools\n\n')
}

fn cached_database_fixture(root string, scenario string) ! {
	os.mkdir_all(os.join_path(root, 'keys'))!
	if scenario == 'parent-file' {
		os.write_file(os.join_path(root, 'sync'), 'keep')!
		return
	}
	os.mkdir(os.join_path(root, 'sync'))!
	path := os.join_path(root, 'sync/core.db')
	match scenario {
		'missing' {}
		'empty' { os.write_file(path, '')! }
		'garbage' { os.write_file(path, '\xff\x00not-an-archive')! }
		'directory' { os.mkdir(path)! }
		'dangling' { os.symlink('absent', path)! }
		'loop' { os.symlink('core.db', path)! }
		'link' {
			os.write_file_array(os.join_path(root, 'real.db'), cached_database_valid_bytes())!
			os.symlink('../real.db', path)!
		}
		'bad-metadata' {
			os.write_file_array(path, cached_database_bytes('%FILENAME%\n/illegal\n\n'))!
		}
		'bad-data' { os.write_file_array(path, cached_database_bytes('%DATA%\ninvalid\n\n'))! }
		'header-truncated' {
			bytes := archivefixtures.tar_bytes([
				archivefixtures.Entry{ name: 'app-1-1/desc', text: '%FILENAME%\napp.pkg.tar\n\n%GROUPS%\ntools\n\n' },
				archivefixtures.Entry{ name: 'next-1-1/desc', text: '%FILENAME%\nnext.pkg.tar\n\n' },
			])
			os.write_file_array(path, bytes[..1124])!
		}
		'data-truncated' {
			bytes := cached_database_bytes('%DESC%\n' + 'x'.repeat(4096) + '\n\n')
			os.write_file_array(path, bytes[..612])!
		}
		else {
			os.write_file_array(path, cached_database_valid_bytes())!
			if scenario == 'unreadable' { os.chmod(path, 0)! }
		}
	}
}

fn cached_database_repair(root string, scenario string) ! {
	path := os.join_path(root, 'sync/core.db')
	if scenario == 'parent-file' {
		assert os.read_file(os.join_path(root, 'sync'))! == 'keep'
		os.rm(os.join_path(root, 'sync'))!
		os.mkdir(os.join_path(root, 'sync'))!
	} else {
		if scenario == 'directory' {
			os.rmdir(path)!
		} else if scenario != 'missing' {
			os.rm(path)!
		}
	}
	os.write_file_array(path, cached_database_valid_bytes())!
}

fn cached_database_reference_queries(mut trace CachedDatabaseTrace, mut db DB, handle &Handle) {
	mut names := []string{}
	mut cache_code := 0
	if values := db.get_pkgcache() {
		cache_code = int(handle.errno())
		for pkg in values.pkgs() { names << pkg.get_name() + ':' + pkg.get_version() }
	} else {
		cache_code = int(handle.errno())
	}
	trace.items << 'cache:${cache_code}:${names.join(',')}'
	if valid := db.get_valid() {
		trace.items << 'valid:${valid}:${int(handle.errno())}'
	} else {
		trace.items << 'valid:false:${int(handle.errno())}'
	}
	found := if _ := db.get_pkg('app') { true } else { false }
	trace.items << 'lookup:${found}:${int(handle.errno())}'
	group := if _ := db.get_group('tools') { true } else { false }
	trace.items << 'group:${group}:${int(handle.errno())}'
}

fn cached_database_reference(root string, scenario string, level int, prior bool) ![]string {
	handle := initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	handle.option_set_gpgdir(os.join_path(root, 'keys'))!
	mut trace := &CachedDatabaseTrace{}
	handle.option_set_eventcb(cached_database_reference_event, trace)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	mut db := handle.register_syncdb('core', level)!
	trace.items << 'registered:${int(handle.errno())}'
	if valid := db.get_valid() {
		trace.items << 'initial-valid:${valid}:${int(handle.errno())}'
	} else {
		trace.items << 'initial-valid:false:${int(handle.errno())}'
	}
	for _ in 0 .. 2 { cached_database_reference_queries(mut trace, mut db, handle) }
	cached_database_repair(root, scenario)!
	trace.items << 'repaired'
	cached_database_reference_queries(mut trace, mut db, handle)
	db.unregister()!
	mut fresh := handle.register_syncdb('core', 0)!
	trace.items << 'fresh:${int(handle.errno())}'
	cached_database_reference_queries(mut trace, mut fresh, handle)
	return trace.items.clone()
}

fn cached_database_core_queries(mut trace CachedDatabaseTrace, mut db engine.Database, handle &engine.Handle) {
	mut names := []string{}
	mut cache_code := 0
	if values := db.package_cache() {
		cache_code = int(handle.errno())
		for pkg in values { names << pkg.name + ':' + pkg.version }
	} else {
		cache_code = int(handle.errno())
	}
	trace.items << 'cache:${cache_code}:${names.join(',')}'
	if valid := db.get_valid() {
		trace.items << 'valid:${valid}:${int(handle.errno())}'
	} else {
		trace.items << 'valid:false:${int(handle.errno())}'
	}
	found := if _ := db.get_pkg('app') { true } else { false }
	trace.items << 'lookup:${found}:${int(handle.errno())}'
	group := if _ := db.get_group('tools') { true } else { false }
	trace.items << 'group:${group}:${int(handle.errno())}'
}

fn cached_database_core(root string, scenario string, level int, prior bool) ![]string {
	mut handle := engine.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	handle.set_string_option(.gpgdir, os.join_path(root, 'keys'))!
	mut trace := &CachedDatabaseTrace{}
	handle.set_retrieval_callback(cached_database_core_event, trace)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	mut db := handle.register_syncdb('core', u32(level))!
	trace.items << 'registered:${int(handle.errno())}'
	if valid := db.get_valid() {
		trace.items << 'initial-valid:${valid}:${int(handle.errno())}'
	} else {
		trace.items << 'initial-valid:false:${int(handle.errno())}'
	}
	for _ in 0 .. 2 { cached_database_core_queries(mut trace, mut db, handle) }
	cached_database_repair(root, scenario)!
	trace.items << 'repaired'
	cached_database_core_queries(mut trace, mut db, handle)
	db.unregister()!
	mut fresh := handle.register_syncdb('core', 0)!
	trace.items << 'fresh:${int(handle.errno())}'
	cached_database_core_queries(mut trace, mut fresh, handle)
	return trace.items.clone()
}

fn cached_database_public_queries(mut trace CachedDatabaseTrace, mut db facade.DB, handle &facade.Handle) {
	mut names := []string{}
	mut cache_code := 0
	if values := db.get_pkgcache() {
		cache_code = int(handle.errno())
		for pkg in values.pkgs() { names << pkg.get_name() + ':' + pkg.get_version() }
	} else {
		cache_code = int(handle.errno())
	}
	trace.items << 'cache:${cache_code}:${names.join(',')}'
	if valid := db.get_valid() {
		trace.items << 'valid:${valid}:${int(handle.errno())}'
	} else {
		trace.items << 'valid:false:${int(handle.errno())}'
	}
	found := if _ := db.get_pkg('app') { true } else { false }
	trace.items << 'lookup:${found}:${int(handle.errno())}'
	group := if _ := db.get_group('tools') { true } else { false }
	trace.items << 'group:${group}:${int(handle.errno())}'
}

fn cached_database_public(root string, scenario string, level int, prior bool) ![]string {
	handle := facade.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	handle.option_set_gpgdir(os.join_path(root, 'keys'))!
	mut trace := &CachedDatabaseTrace{}
	handle.option_set_eventcb(cached_database_public_event, trace)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	mut db := handle.register_syncdb('core', level)!
	trace.items << 'registered:${int(handle.errno())}'
	if valid := db.get_valid() {
		trace.items << 'initial-valid:${valid}:${int(handle.errno())}'
	} else {
		trace.items << 'initial-valid:false:${int(handle.errno())}'
	}
	for _ in 0 .. 2 { cached_database_public_queries(mut trace, mut db, handle) }
	cached_database_repair(root, scenario)!
	trace.items << 'repaired'
	cached_database_public_queries(mut trace, mut db, handle)
	db.unregister()!
	mut fresh := handle.register_syncdb('core', 0)!
	trace.items << 'fresh:${int(handle.errno())}'
	cached_database_public_queries(mut trace, mut fresh, handle)
	return trace.items.clone()
}

fn test_cached_database_failures_revalidation_and_re_registration_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-cached-db-state-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut mismatches := []string{}
	for scenario in ['valid', 'empty', 'garbage', 'directory', 'unreadable', 'missing', 'dangling',
		'link', 'loop', 'parent-file', 'bad-metadata', 'bad-data', 'header-truncated', 'data-truncated'] {
		for level in [0, 1024, 3072] {
			for prior in [false, true] {
				mut expected := []string{}
				for backend in ['reference', 'core', 'public'] {
					root := os.join_path(base, scenario, level.str(), prior.str(), backend)
					cached_database_fixture(root, scenario)!
					result := match backend {
						'reference' { cached_database_reference(root, scenario, level, prior)! }
						'core' { cached_database_core(root, scenario, level, prior)! }
						else { cached_database_public(root, scenario, level, prior)! }
					}
					if backend == 'reference' {
						expected = result.clone()
					} else {
						mut wanted := expected.clone()
						if scenario == 'missing' {
							// source caches an empty group list after failure and then clears errno.
							assert expected.filter(it == 'group:false:0').len == 2
							assert result.filter(it == 'group:false:15').len == 3
							wanted = expected.map(if it == 'group:false:0' {
								'group:false:15'
							} else {
								it
							})
						} else if scenario == 'header-truncated' && level != 1024 {
							// a failed group load must not hide groups once the archive is repaired.
							assert expected.contains('cache:51:')
							assert expected.filter(it == 'group:false:0').len == 1
							assert result.filter(it == 'group:true:0').len == 2
							wanted = expected.map(if it == 'group:false:0' {
								'group:true:0'
							} else {
								it
							})
						}
						if result != wanted {
							mismatches << '${scenario}/${level}/${prior}/${backend}:\n${result}\n!=\n${wanted}'
						}
					}
				}
			}
		}
	}
	assert mismatches.len == 0, mismatches.join('\n')
}

fn test_sync_archive_descriptors_close_after_success_and_failure() ! {
	$if !linux {
		return
	}
	base := os.join_path(os.vtmp_dir(), 'alpm-cached-db-descriptors-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for scenario in ['valid', 'garbage', 'directory', 'header-truncated', 'data-truncated'] {
		root := os.join_path(base, scenario)
		cached_database_fixture(root, scenario)!
		mut handle := engine.initialize('/', root)!
		defer { handle.release() or { eprintln(err) } }
		// warm up archive support before measuring repeated owned descriptor lifetimes.
		mut warm := handle.register_syncdb('core', 0)!
		warm.package_cache() or { assert scenario != 'valid' }
		warm.unregister()!
		before := os.ls('/proc/self/fd')!.len
		for _ in 0 .. 32 {
			mut db := handle.register_syncdb('core', 0)!
			if packages := db.package_cache() {
				assert scenario == 'valid'
				assert packages.len == 1
			} else {
				assert scenario != 'valid'
				assert int(handle.errno()) == match scenario {
					'header-truncated' { 51 }
					'data-truncated' { 16 }
					else { 11 }
				}
			}
			db.unregister()!
		}
		assert os.ls('/proc/self/fd')!.len == before, scenario
	}
}
