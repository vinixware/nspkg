module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import os

#include "@DIR/../reference_log.h"

type LifecycleLog = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, LifecycleLog, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

struct LifecycleTrace {
mut:
	lines []string
}

fn lifecycle_line(context voidptr, level u32, message string) {
	if level != 4 || !(message.starts_with('unregistering database ')
		|| message.starts_with('freeing package cache ')
		|| message.starts_with('freeing group cache ')) {
		return
	}
	mut state := unsafe { &LifecycleTrace(context) }
	state.lines << message
}

fn lifecycle_reference_log(context voidptr, level u32, message &u8) {
	lifecycle_line(context, level, unsafe { tos_clone(message) })
}

fn lifecycle_public_log(context voidptr, level facade.LogLevel, message &u8) {
	lifecycle_reference_log(context, u32(level), message)
}

fn lifecycle_core_log(context voidptr, level engine.LogLevel, message string) {
	lifecycle_line(context, u32(level), message)
}

fn lifecycle_fixture(root string) ! {
	os.mkdir_all(os.join_path(root, 'local', 'pkg-1-1'))!
	os.mkdir_all(os.join_path(root, 'sync'))!
	os.write_file(os.join_path(root, 'local', 'ALPM_DB_VERSION'), '9\n')!
	desc := '%NAME%\npkg\n\n%VERSION%\n1-1\n\n%GROUPS%\ntools\n\n'
	os.write_file(os.join_path(root, 'local', 'pkg-1-1', 'desc'), desc)!
	for name in ['core', 'extra'] {
		archivefixtures.write(os.join_path(root, 'sync', '${name}.db'), [
			archivefixtures.Entry{ name: 'pkg-1-1/desc', text: desc },
		], false)!
	}
}

fn test_registration_names_and_transaction_guards_match_c() ! {
	root := os.join_path(os.vtmp_dir(), 'alpm-registration-state-${os.getpid()}')
	lifecycle_fixture(root)!
	defer { os.rmdir_all(root) or { eprintln(err) } }
	mut mismatches := []string{}
	for active in [false, true] {
		for prior in [false, true] {
			old := initialize('/', root)!
			defer { old.release() or { eprintln(err) } }
			public := facade.initialize('/', root)!
			defer { public.release() or { eprintln(err) } }
			mut native := engine.initialize('/', root)!
			defer { native.release() or { eprintln(err) } }
			old.register_syncdb('core', 0)!
			public.register_syncdb('core', 0)!
			native.register_syncdb('core', 0)!
			if active {
				old.trans_init(.nolock)!
				public.trans_init(.nolock)!
				native.start_transaction(.nolock)!
			}
			defer {
				if active {
					old.trans_release() or { eprintln(err) }
					public.trans_release() or { eprintln(err) }
					native.release_transaction() or { eprintln(err) }
				}
			}
			for name in ['', '\x00suffix', 'local\x00tail', 'core\x00tail', 'core\x00/bad',
				'bad/name\x00core', 'extra\x00tail', 'extra', 'new\x00/ignored', 'valid', 'valid\x00again'] {
				old.option_get_root()
				public.option_get_root()
				native.validate_handle()!
				if prior {
					if _ := old.register_syncdb('', 0) {
						assert false
					}
					if _ := public.register_syncdb('', 0) {
						assert false
					}
					if _ := native.register_syncdb('', 0) {
						assert false
					}
				}
				mut expected := ''
				if db := old.register_syncdb(name, 0) { expected = db.get_name() }
				mut actual := ''
				if db := public.register_syncdb(name, 0) { actual = db.get_name() }
				mut core_name := ''
				if db := native.register_syncdb(name, 0) { core_name = db.name }
				if actual != expected || core_name != expected
					|| [int(public.errno()), int(native.errno())] != [
						int(old.errno()),
						int(old.errno()),
					] {
					mismatches << '${active}/${prior}/${name.bytes()}: names ${actual.bytes()}/${core_name.bytes()} != ${expected.bytes()}; errors ${int(public.errno())}/${int(native.errno())} != ${int(old.errno())}'
				}
				mut reference_dbs := old.get_syncdbs()!
				mut public_dbs := public.get_syncdbs()!
				assert public_dbs.dbs().map(it.get_name()) == reference_dbs.dbs().map(it.get_name())
				assert native.sync_databases()!.map(it.name) == reference_dbs.dbs().map(it.get_name())
			}
		}
	}
	assert mismatches.len == 0, mismatches[..int_min(8, mismatches.len)].join('\n')
}

fn test_database_unregistration_guards_state_and_lifecycle_logs_match_c() ! {
	root := os.join_path(os.vtmp_dir(), 'alpm-unregister-state-${os.getpid()}')
	lifecycle_fixture(root)!
	defer { os.rmdir_all(root) or { eprintln(err) } }
	for operation in ['single', 'all', 'release'] {
		for depth in 0 .. 3 {
			for active in [false, true] {
				old := initialize('/', root)!
				mut old_released := false
				defer { if !old_released { old.release() or { eprintln(err) } } }
				public := facade.initialize('/', root)!
				mut public_released := false
				defer { if !public_released { public.release() or { eprintln(err) } } }
				mut native := engine.initialize('/', root)!
				mut native_released := false
				defer { if !native_released { native.release() or { eprintln(err) } } }
				old_local := old.get_localdb()!
				public_local := public.get_localdb()!
				mut native_local := native.local_database()!
				old_core := old.register_syncdb('core', 0)!
				public_core := public.register_syncdb('core', 0)!
				mut native_core := native.register_syncdb('core', 0)!
				old_extra := old.register_syncdb('extra', 0)!
				public_extra := public.register_syncdb('extra', 0)!
				mut native_extra := native.register_syncdb('extra', 0)!
				if depth > 0 {
					for db in [old_local, old_core, old_extra] {
						assert db.get_pkgcache() != none
					}
					for db in [public_local, public_core, public_extra] {
						assert db.get_pkgcache() != none
					}
					native_local.package_cache()!
					native_core.package_cache()!
					native_extra.package_cache()!
				}
				if depth > 1 {
					for db in [old_local, old_core, old_extra] {
						assert db.get_groupcache() != none
					}
					for db in [public_local, public_core, public_extra] {
						assert db.get_groupcache() != none
					}
					native_local.group_cache()!
					native_core.group_cache()!
					native_extra.group_cache()!
				}
				mut expected_trace := LifecycleTrace{}
				mut actual_trace := LifecycleTrace{}
				mut core_trace := LifecycleTrace{}
				adapter := C.v_alpm_reference_log_install(old, lifecycle_reference_log, &expected_trace)
				defer {
					if old_released {
						C.free(adapter)
					} else {
						C.v_alpm_reference_log_remove(old, adapter)
					}
				}
				public.option_set_logcb_line(lifecycle_public_log, &actual_trace)!
				native.set_log_callback(lifecycle_core_log, &core_trace)!
				if active {
					old.trans_init(.nolock)!
					public.trans_init(.nolock)!
					native.start_transaction(.nolock)!
				}
				defer {
					if active {
						old.trans_release() or { eprintln(err) }
						public.trans_release() or { eprintln(err) }
						native.release_transaction() or { eprintln(err) }
					}
				}
				if _ := old.register_syncdb('', 0) {
					assert false
				}
				if _ := public.register_syncdb('', 0) {
					assert false
				}
				if _ := native.register_syncdb('', 0) {
					assert false
				}
				mut expected_code := -1
				mut actual_code := -1
				mut core_code := -1
				match operation {
					'single' {
						old_core.unregister() or { expected_code = err.code() }
						public_core.unregister() or { actual_code = err.code() }
						native_core.unregister() or { core_code = err.code() }
					}
					'all' {
						old.unregister_all_syncdbs() or { expected_code = err.code() }
						public.unregister_all_syncdbs() or { actual_code = err.code() }
						native.unregister_syncdbs() or { core_code = err.code() }
					}
					else {
						old.release() or { expected_code = err.code() }
						old_released = expected_code == -1
						public.release() or { actual_code = err.code() }
						public_released = actual_code == -1
						native.release() or { core_code = err.code() }
						native_released = core_code == -1
					}
				}
				label := '${operation}/${depth}/${active}'
				assert [actual_code, core_code] == [expected_code, expected_code], label
				assert expected_code == if active { int(Errno.trans_not_null) } else { -1 }, label
				assert actual_trace.lines == expected_trace.lines, label
				assert core_trace.lines == expected_trace.lines, label
				if !old_released {
					assert [int(public.errno()), int(native.errno())] == [
						int(old.errno()),
						int(old.errno()),
					], label
					mut reference_dbs := C.oracle_alpm_get_syncdbs(old)
					mut public_dbs := public.get_syncdbs()!
					assert public_dbs.dbs().map(it.get_name()) == reference_dbs.dbs().map(it.get_name()), label
					assert native.sync_databases()!.map(it.name) == reference_dbs.dbs().map(it.get_name()), label
					assert voidptr(public.get_localdb()!) == voidptr(public_local), label
					assert voidptr(old.get_localdb()!) == voidptr(old_local), label
					if !active {
						old.register_syncdb('core', 0)!
						public.register_syncdb('core', 0)!
						native.register_syncdb('core', 0)!
					}
				}
			}
		}
	}
}

fn compare_database_lookup(root string, local bool, warm bool, prior bool, query string, group bool) ! {
	old := initialize('/', root)!
	defer { old.release() or { eprintln(err) } }
	public := facade.initialize('/', root)!
	defer { public.release() or { eprintln(err) } }
	mut native := engine.initialize('/', root)!
	defer { native.release() or { eprintln(err) } }
	db := if local { old.get_localdb()! } else { old.register_syncdb('core', 0)! }
	public_db := if local { public.get_localdb()! } else { public.register_syncdb('core', 0)! }
	mut native_db := if local {
		native.local_database()!
	} else {
		native.register_syncdb('core', 0)!
	}
	if warm {
		db.get_pkgcache()
		public_db.get_pkgcache()
		native_db.package_cache() or {}
	}
	old.option_get_root()
	public.option_get_root()
	native.validate_handle()!
	if prior {
		if _ := old.register_syncdb('', 0) {
			assert false
		}
		if _ := public.register_syncdb('', 0) {
			assert false
		}
		if _ := native.register_syncdb('', 0) {
			assert false
		}
	}
	mut expected := ''
	mut actual := ''
	mut core_value := ''
	if group {
		if found := db.get_group(query) { expected = found.get_name() }
		if found := public_db.get_group(query) { actual = found.get_name() }
		if found := native_db.get_group(query) { core_value = found.name }
	} else {
		if found := db.get_pkg(query) { expected = found.get_name() }
		if found := public_db.get_pkg(query) { actual = found.get_name() }
		if found := native_db.get_pkg(query) { core_value = found.name }
	}
	label := '${root}/${local}/${warm}/${prior}/${query.bytes()}/${group}'
	assert [actual, core_value] == [expected, expected], label
	assert [int(public.errno()), int(native.errno())] == [int(old.errno()), int(old.errno())], label
}

fn test_database_package_and_group_names_follow_c_string_boundaries() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-database-lookups-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for state in ['valid', 'missing', 'malformed', 'local'] {
		root := os.join_path(base, state)
		lifecycle_fixture(root)!
		if state == 'missing' { os.rm(os.join_path(root, 'sync', 'core.db'))! }
		if state == 'malformed' {
			os.write_file(os.join_path(root, 'sync', 'core.db'), 'not an archive')!
		}
		for warm in [false, true] {
			for prior in [false, true] {
				for query in ['', '\x00suffix', 'pkg', 'pkg\x00suffix', 'tools', 'tools\x00suffix',
					'missing', 'missing\x00pkg'] {
					for group in [false, true] {
						compare_database_lookup(root, state == 'local', warm, prior, query, group)!
					}
				}
			}
		}
	}
}
