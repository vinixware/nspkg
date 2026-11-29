module coracle

import nspkg as facade
import nspkg.engine
import os

#include "@DIR/../reference_log.h"

type LocalPopulationLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, LocalPopulationLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)
fn C.mkfifo(&char, u32) i32

struct LocalPopulationTrace {
	base string
mut:
	items           []string
	close_directory bool
	vanish          bool
	did_close       bool
}

fn (mut trace LocalPopulationTrace) log(level u32, message string) {
	// RET_ERR embeds C function/file locations rather than cache diagnostics.
	if level == 4 && message.starts_with('returning error ') { return }
	if level == 8 && message.starts_with('loading package data for ') {
		if trace.close_directory {
			target := os.join_path(trace.base, 'local')
			for name in os.ls('/proc/self/fd') or {
				assert false, err.msg()
				[]string{}
			} {
				actual := os.readlink('/proc/self/fd/' + name) or { continue }
				if actual == target {
					assert C.close(i32(name.int())) == 0
					trace.did_close = true
					trace.close_directory = false
					break
				}
			}
			assert trace.did_close
		}
		if trace.vanish {
			os.rmdir(os.join_path(trace.base, 'local/app-1-1')) or { assert false, err.msg() }
			trace.vanish = false
		}
	}
	trace.items << 'log:${level}:' + message.replace(trace.base, 'BASE')
}

fn local_population_reference_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &LocalPopulationTrace(context) }
	trace.log(level, unsafe { cstring_to_vstring(message) })
}

fn local_population_public_log(context voidptr, level facade.LogLevel, message &u8) {
	mut trace := unsafe { &LocalPopulationTrace(context) }
	trace.log(u32(level), unsafe { cstring_to_vstring(message) })
}

fn local_population_core_log(context voidptr, level engine.LogLevel, message string) {
	mut trace := unsafe { &LocalPopulationTrace(context) }
	trace.log(u32(level), message)
}

struct LocalPopulationOutcome {
	first       []string
	first_code  int
	second      []string
	second_code int
	items       []string
	did_close   bool
}

fn local_population_fixture(root string, scenario string) ! {
	os.mkdir_all(os.join_path(root, 'local'))!
	os.write_file(os.join_path(root, 'local/ALPM_DB_VERSION'), '9\n')!
	mut entries := match scenario {
		'empty' { []string{} }
		'unsorted' { ['z-2-1', 'a-1-1', 'mid-1-9'] }
		'duplicate' { ['app-2-1', 'app-1-1'] }
		'invalid' { ['invalid', 'foo-1', '-1-1', 'good-1-1'] }
		'name-dot' { ['.hidden-1-1'] }
		'name-dash' { ['-bad-1-1'] }
		'name-space' { ['name with space-1-1'] }
		'name-colon' { ['bad:char-1-1'] }
		'name-star' { ['star*-1-1'] }
		'name-question' { ['?-1-1'] }
		'name-glob' { ['*-1-1'] }
		'name-unicode' { ['ümlaut-1-1'] }
		'empty-release' { ['app-1-'] }
		else { ['app-1-1'] }
	}
	if scenario == 'closed-directory' {
		for index in 0 .. 2000 { entries << 'pkg${index:04}-1-1' }
	}
	for entry in entries { os.mkdir(os.join_path(root, 'local', entry))! }
	match scenario {
		'nondirectory' { os.write_file(os.join_path(root, 'local/file-1-1'), 'not a directory')! }
		'symlink' {
			os.mkdir(os.join_path(root, 'elsewhere'))!
			os.symlink(os.join_path(root, 'elsewhere'), os.join_path(root, 'local/link-1-1'))!
			os.symlink('absent', os.join_path(root, 'local/dangling-1-1'))!
		}
		'fifo' {
			path := os.join_path(root, 'local/fifo-1-1')
			assert C.mkfifo(unsafe { &char(path.str) }, 0o600) == 0
		}
		else {}
	}
}

fn local_population_disrupt(root string, scenario string) ! {
	path := os.join_path(root, 'local')
	match scenario {
		'missing-directory', 'file-directory' {
			os.rename(path, os.join_path(root, 'held-local'))!
			if scenario == 'file-directory' { os.write_file(path, 'keep this file')! }
		}
		'unreadable-directory' { os.chmod(path, 0)! }
		'denied-entry' { os.chmod(os.join_path(path, 'app-1-1'), 0)! }
		else {}
	}
}

fn local_population_restore(root string, scenario string) ! {
	path := os.join_path(root, 'local')
	match scenario {
		'missing-directory', 'file-directory' {
			if scenario == 'file-directory' {
				assert os.read_file(path)! == 'keep this file'
				os.rm(path)!
			}
			os.rename(os.join_path(root, 'held-local'), path)!
		}
		'unreadable-directory' { os.chmod(path, 0o755)! }
		'denied-entry' { os.chmod(os.join_path(path, 'app-1-1'), 0o755)! }
		'vanish' { os.mkdir(os.join_path(path, 'app-1-1'))! }
		else {}
	}
}

fn local_population_reference(root string, scenario string, prior bool) !LocalPopulationOutcome {
	handle := initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	db := handle.get_localdb()!
	mut trace := &LocalPopulationTrace{ base: root, close_directory: scenario == 'closed-directory', vanish: scenario == 'vanish' }
	state := C.v_alpm_reference_log_install(handle, local_population_reference_log, trace)
	defer { C.v_alpm_reference_log_remove(handle, state) }
	local_population_disrupt(root, scenario)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	mut first := []string{}
	mut first_code := 0
	mut second := []string{}
	mut second_code := 0
	for attempt in 0 .. 2 {
		trace.items << 'call:' + attempt.str()
		mut packages := []string{}
		mut code := 0
		if list := db.get_pkgcache() {
			code = int(handle.errno())
			for pkg in list.pkgs() { packages << pkg.get_name() + ':' + pkg.get_version() }
		} else {
			code = int(handle.errno())
		}
		trace.items << 'result:' + attempt.str() + ':' + code.str()
		if attempt == 0 {
			first = packages.clone()
			first_code = code
			local_population_restore(root, scenario)!
		} else {
			second = packages.clone()
			second_code = code
		}
	}
	return LocalPopulationOutcome{
		first:       first
		first_code:  first_code
		second:      second
		second_code: second_code
		items:       trace.items.clone()
		did_close:   trace.did_close
	}
}

fn local_population_core(root string, scenario string, prior bool) !LocalPopulationOutcome {
	mut handle := engine.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	mut db := handle.local_database()!
	mut trace := &LocalPopulationTrace{ base: root, close_directory: scenario == 'closed-directory', vanish: scenario == 'vanish' }
	handle.set_log_callback(local_population_core_log, trace)!
	local_population_disrupt(root, scenario)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	mut first := []string{}
	mut first_code := 0
	mut second := []string{}
	mut second_code := 0
	for attempt in 0 .. 2 {
		trace.items << 'call:' + attempt.str()
		mut packages := []string{}
		mut code := 0
		if list := db.package_cache() {
			code = int(handle.errno())
			for pkg in list { packages << pkg.name + ':' + pkg.version }
		} else {
			code = int(handle.errno())
		}
		trace.items << 'result:' + attempt.str() + ':' + code.str()
		if attempt == 0 {
			first = packages.clone()
			first_code = code
			local_population_restore(root, scenario)!
		} else {
			second = packages.clone()
			second_code = code
		}
	}
	return LocalPopulationOutcome{
		first:       first
		first_code:  first_code
		second:      second
		second_code: second_code
		items:       trace.items.clone()
		did_close:   trace.did_close
	}
}

fn local_population_public(root string, scenario string, prior bool) !LocalPopulationOutcome {
	handle := facade.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	db := handle.get_localdb()!
	mut trace := &LocalPopulationTrace{ base: root, close_directory: scenario == 'closed-directory', vanish: scenario == 'vanish' }
	handle.option_set_logcb_line(local_population_public_log, trace)!
	local_population_disrupt(root, scenario)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	mut first := []string{}
	mut first_code := 0
	mut second := []string{}
	mut second_code := 0
	for attempt in 0 .. 2 {
		trace.items << 'call:' + attempt.str()
		mut packages := []string{}
		mut code := 0
		if list := db.get_pkgcache() {
			code = int(handle.errno())
			for pkg in list.pkgs() { packages << pkg.get_name() + ':' + pkg.get_version() }
		} else {
			code = int(handle.errno())
		}
		trace.items << 'result:' + attempt.str() + ':' + code.str()
		if attempt == 0 {
			first = packages.clone()
			first_code = code
			local_population_restore(root, scenario)!
		} else {
			second = packages.clone()
			second_code = code
		}
	}
	return LocalPopulationOutcome{
		first:       first
		first_code:  first_code
		second:      second
		second_code: second_code
		items:       trace.items.clone()
		did_close:   trace.did_close
	}
}

fn test_local_population_metadata_messages_cache_order_and_retries_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-local-population-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for scenario in ['empty', 'single', 'unsorted', 'duplicate', 'invalid', 'name-dot', 'name-dash',
		'name-space', 'name-colon', 'name-star', 'name-question', 'name-glob', 'name-unicode',
		'empty-release', 'nondirectory', 'symlink', 'fifo', 'denied-entry', 'vanish',
		'missing-directory', 'file-directory', 'unreadable-directory', 'closed-directory'] {
		for prior in [false, true] {
			root := os.join_path(base, scenario, prior.str())
			local_population_fixture(root, scenario)!
			expected := local_population_reference(root, scenario, prior)!
			for backend in ['core', 'public'] {
				actual := if backend == 'core' {
					local_population_core(root, scenario, prior)!
				} else {
					local_population_public(root, scenario, prior)!
				}
				context := '${scenario}/${prior}/${backend}'
				if scenario == 'symlink' {
					// source builds without d_type checks follow links; native keeps its guard.
					assert expected.first in [['app:1-1'], ['app:1-1', 'link:1-1']], context
					assert actual.first == ['app:1-1'], context
					assert actual.second == actual.first, context
					assert actual.first_code == 0 && actual.second_code == 0, context
				} else if scenario == 'closed-directory' {
					// source readdir errors silently commit a partial cache; native retries.
					assert expected.did_close && expected.first_code == 0, context
					assert expected.first.len > 0 && expected.first.len < 2001, context
					assert expected.second == expected.first, context
					assert actual.did_close, context
					assert actual.first_code == int(Errno.db_open), context
					assert actual.first.len == 0, context
					assert actual.second_code == 0, context
					assert actual.second.len == 2001, context
					assert expected.first.all(it in actual.second), context
				} else {
					assert actual == expected, '${context}:\n${actual}\n!=\n${expected}'
				}
			}
		}
	}
}
