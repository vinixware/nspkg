module coracle

import nspkg as facade
import os

fn public_database_strings(values []string) &facade.List {
	mut list := &facade.List(unsafe { nil })
	for value in values { list = list.add(value.str) }
	return list
}

fn reference_database_strings(values []string) &List {
	mut list := &List(unsafe { nil })
	for value in values { list = list.add(value.str) }
	return list
}

fn public_server_values(db &facade.DB, cached bool) []string {
	if cached {
		mut list := db.get_cache_servers() or { return []string{} }
		return list.strs().map(it.clone())
	}
	mut list := db.get_servers()
	return list.strs().map(it.clone())
}

fn reference_server_values(db &DB, cached bool) []string {
	if cached {
		mut list := db.get_cache_servers() or { return []string{} }
		return list.strs().map(it.clone())
	}
	mut list := db.get_servers()
	return list.strs().map(it.clone())
}

fn compare_database_error_operation(base string, operation string, local bool, previous_error bool, use_default bool) ! {
	os.mkdir_all(base)!
	actual := facade.initialize('/', base)!
	defer { actual.release() or { eprintln(err) } }
	reference := initialize('/', base)!
	defer { reference.release() or { eprintln(err) } }
	actual.option_set_default_siglevel(.package | .package_optional)!
	reference.option_set_default_siglevel(.package | .package_optional)!
	level := if use_default { int(facade.SigLevel.use_default) } else { 0 }
	db := if local { actual.get_localdb()! } else { actual.register_syncdb('core', level)! }
	old := if local { reference.get_localdb()! } else { reference.register_syncdb('core', level)! }
	db.add_server('https://mirror.invalid/repo/')!
	old.add_server('https://mirror.invalid/repo/')!
	db.add_cache_server('https://cache.invalid/repo/')!
	old.add_cache_server('https://cache.invalid/repo/')!
	if previous_error {
		db.add_server('') or { assert actual.errno() == .wrong_args }
		old.add_server('') or { assert reference.errno() == .wrong_args }
		assert actual.errno() == .wrong_args
		assert reference.errno() == .wrong_args
	}
	before_detail := actual.error().msg()
	mut got := ''
	mut want := ''
	mut native_failed := false
	mut reference_failed := false
	match operation {
		'name' {
			got = db.get_name()
			want = old.get_name()
		}
		'handle' {
			assert db.get_handle() == actual
			assert old.get_handle() == reference
		}
		'siglevel' {
			got = u32(db.get_siglevel()).str()
			want = u32(old.get_siglevel()).str()
		}
		'servers' {
			got = public_server_values(db, false).str()
			want = reference_server_values(old, false).str()
		}
		'cache-servers' {
			got = public_server_values(db, true).str()
			want = reference_server_values(old, true).str()
		}
		'get-usage' {
			got = u32(db.get_usage() or { return error('missing public usage') }).str()
			want = u32(old.get_usage() or { return error('missing reference usage') }).str()
		}
		'set-usage' {
			db.set_usage(.search | .install)!
			old.set_usage(.search | .install)!
		}
		else {
			cached := operation.contains('cache')
			values := if operation.starts_with('clear') {
				[]string{}
			} else if operation.ends_with('partial-error') {
				['https://next.invalid/one/', '', 'https://next.invalid/two/']
			} else {
				['https://next.invalid/one/', 'https://next.invalid/two/']
			}
			list := public_database_strings(values)
			defer { list.free() }
			old_list := reference_database_strings(values)
			defer { old_list.free() }
			if cached {
				db.set_cache_servers(list) or { native_failed = true }
				old.set_cache_servers(old_list) or { reference_failed = true }
			} else {
				db.set_servers(list) or { native_failed = true }
				old.set_servers(old_list) or { reference_failed = true }
			}
		}
	}
	assert native_failed == reference_failed, operation
	assert native_failed == operation.ends_with('partial-error'), operation
	assert got == want, operation
	assert int(actual.errno()) == int(reference.errno()), '${operation}: native=${actual.errno()} reference=${reference.errno()}'
	if previous_error && !operation.starts_with('set-servers') && !operation.starts_with('set-cache-servers') {
		assert actual.errno() == .wrong_args, operation
		assert actual.error().msg() == before_detail, operation
	}
	assert public_server_values(db, false) == reference_server_values(old, false), operation
	assert public_server_values(db, true) == reference_server_values(old, true), operation
	assert u32(db.get_usage() or { return error('missing final public usage') }) == u32(old.get_usage() or { return error('missing final reference usage') }), operation
}

fn test_public_database_metadata_and_list_setters_preserve_source_error_state() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-public-database-errors-${os.getpid()}')
	defer { os.rmdir_all(base) or { eprintln(err) } }
	operations := ['name', 'handle', 'siglevel', 'servers', 'cache-servers', 'get-usage', 'set-usage',
		'clear-servers', 'clear-cache-servers', 'set-servers', 'set-cache-servers',
		'set-servers-partial-error', 'set-cache-servers-partial-error']
	for operation in operations {
		for local in [false, true] {
			for previous_error in [false, true] {
				for use_default in [false, true] {
					path := os.join_path(base, '${operation}-${local}-${previous_error}-${use_default}')
					compare_database_error_operation(path, operation, local, previous_error, use_default)!
				}
			}
		}
	}
}

fn compare_database_server_mutation(base string, operation string, value string, cached bool, local bool, previous_error bool) ! {
	os.mkdir_all(base)!
	actual := facade.initialize('/', base)!
	defer { actual.release() or { eprintln(err) } }
	reference := initialize('/', base)!
	defer { reference.release() or { eprintln(err) } }
	db := if local { actual.get_localdb()! } else { actual.register_syncdb('core', 0)! }
	old := if local { reference.get_localdb()! } else { reference.register_syncdb('core', 0)! }
	initial := ['https://mirror.invalid/repo/', 'https://mirror.invalid/repo/', '/']
	for input in initial {
		if cached {
			db.add_cache_server(input)!
			old.add_cache_server(input)!
		} else {
			db.add_server(input)!
			old.add_server(input)!
		}
	}
	if previous_error {
		db.add_server('') or { assert actual.errno() == .wrong_args }
		old.add_server('') or { assert reference.errno() == .wrong_args }
	}
	mut native_failed := false
	mut reference_status := 0
	match operation {
		'add' {
			if cached {
				db.add_cache_server(value) or { native_failed = true }
				reference_status = C.oracle_alpm_db_add_cache_server(old, value.str)
			} else {
				db.add_server(value) or { native_failed = true }
				reference_status = C.oracle_alpm_db_add_server(old, value.str)
			}
		}
		'remove' {
			// db.c returns 1 for no action, a successful V Result with unchanged contents.
			if cached {
				db.remove_cache_server(value) or { native_failed = true }
				reference_status = C.oracle_alpm_db_remove_cache_server(old, value.str)
			} else {
				db.remove_server(value) or { native_failed = true }
				reference_status = C.oracle_alpm_db_remove_server(old, value.str)
			}
		}
		else {
			values := ['https://first.invalid/repo/', value, 'https://last.invalid/repo/']
			list := public_database_strings(values)
			defer { list.free() }
			old_list := reference_database_strings(values)
			defer { old_list.free() }
			if cached {
				db.set_cache_servers(list) or { native_failed = true }
				reference_status = C.oracle_alpm_db_set_cache_servers(old, old_list)
			} else {
				db.set_servers(list) or { native_failed = true }
				reference_status = C.oracle_alpm_db_set_servers(old, old_list)
			}
		}
	}
	assert native_failed == (reference_status < 0), '${operation}: ${value.bytes()}'
	assert int(actual.errno()) == int(reference.errno()), '${operation}: ${value.bytes()}'
	assert public_server_values(db, cached) == reference_server_values(old, cached), '${operation}: ${value.bytes()}'
}

fn test_public_database_server_mutations_match_c_string_and_no_action_semantics() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-public-database-urls-${os.getpid()}')
	defer { os.rmdir_all(base) or { eprintln(err) } }
	values := ['', '\x00suffix', '/', '//', 'https://mirror.invalid/repo/',
		'https://mirror.invalid/repo//', 'https://mirror.invalid/repo/\x00ignored',
		'https://mirror.invalid/repo\x00/', 'not-a-url/', 'https://mirror.invalid/repo?query=/']
	for index, value in values {
		for operation in ['add', 'remove', 'set'] {
			for cached in [false, true] {
				for local in [false, true] {
					for previous_error in [false, true] {
						path := os.join_path(base, '${index}-${operation}-${cached}-${local}-${previous_error}')
						compare_database_server_mutation(path, operation, value, cached, local, previous_error)!
					}
				}
			}
		}
	}
}
