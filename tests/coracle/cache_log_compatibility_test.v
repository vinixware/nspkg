module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import os
import rand

#include "@DIR/../reference_log.h"

type CacheLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, CacheLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)
fn C.mkfifo(&char, u32) i32

fn cache_reference_strings(values []string) &List {
	mut list := &List(unsafe { nil })
	for value in values { list = list.add(value.str) }
	return list
}

fn cache_public_strings(values []string) &facade.List {
	mut list := &facade.List(unsafe { nil })
	for value in values { list = list.add(value.str) }
	return list
}

struct CacheLogTrace {
	base           string
	name           string
	fail           bool
	fail_signature bool
mut:
	items          []string
	remove_on_done bool
	partial_action string
}

fn (trace &CacheLogTrace) normalized(text string) string {
	return text.replace(trace.base, 'BASE')
}

fn cache_debug_message(message string) bool {
	return message.starts_with('found cached pkg: ') || message.starts_with('using cachedir: ')
		|| message.starts_with('skipping cachedir, ') || (message.starts_with('"') && message.contains('" is not writable: '))
		|| message == 'using (package - .part) size\n' || message.starts_with('setting download size ')
}

fn (mut trace CacheLogTrace) log(level u32, message string) {
	if level !in [u32(1), 2] && !(level == 4 && cache_debug_message(message)) { return }
	trace.items << 'log:${level}:' + trace.normalized(message)
	if message.starts_with('found cached pkg: ') && message.ends_with('.part\n') && trace.partial_action != '' {
		path := message.all_after('found cached pkg: ').trim_right('\n')
		if trace.partial_action == 'remove' {
			os.rm(path) or { assert false, err.msg() }
		} else {
			os.write_file_array(path, []u8{len: 60}) or { assert false, err.msg() }
		}
		trace.partial_action = ''
	}
}

fn cache_reference_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &CacheLogTrace(context) }
	trace.log(level, unsafe { cstring_to_vstring(message) })
}

fn cache_public_log(context voidptr, level facade.LogLevel, message &u8) {
	mut trace := unsafe { &CacheLogTrace(context) }
	trace.log(u32(level), unsafe { cstring_to_vstring(message) })
}

fn cache_native_log(context voidptr, level engine.LogLevel, message string) {
	mut trace := unsafe { &CacheLogTrace(context) }
	trace.log(u32(level), message)
}

fn (mut trace CacheLogTrace) fetch(url string, directory string, force bool) int {
	name := url.all_after_last('/')
	trace.items << 'fetch:${name}:${trace.normalized(directory)}:${force}'
	if trace.fail || (trace.fail_signature && name.ends_with('.sig')) { return -1 }
	os.write_file(os.join_path(directory, name), if name.ends_with('.sig') {
		'signature'
	} else {
		'payload'
	}) or { return -1 }
	return 0
}

fn cache_reference_fetch(context voidptr, url &u8, directory &u8, force i32) i32 {
	mut trace := unsafe { &CacheLogTrace(context) }
	return i32(trace.fetch(unsafe { cstring_to_vstring(url) }, unsafe { cstring_to_vstring(directory) }, force != 0))
}

fn cache_native_fetch(context voidptr, request engine.FetchRequest) int {
	mut trace := unsafe { &CacheLogTrace(context) }
	return trace.fetch(request.url, request.directory, request.force)
}

fn (mut trace CacheLogTrace) event(name string, count int) {
	trace.items << 'event:${name}:${count}'
	if name == 'done' && trace.remove_on_done {
		os.rm(os.join_path(trace.base, 'a', trace.name)) or { assert false, err.msg() }
		trace.remove_on_done = false
	}
}

fn cache_reference_event(context voidptr, event &Event) {
	mut trace := unsafe { &CacheLogTrace(context) }
	match unsafe { event.type_ } {
		.pkg_retrieve_start { trace.event('start', int(unsafe { event.pkg_retrieve.num })) }
		.pkg_retrieve_done { trace.event('done', 0) }
		.pkg_retrieve_failed { trace.event('failed', 0) }
		else {}
	}
}

fn cache_public_event(context voidptr, event &facade.Event) {
	cache_reference_event(context, unsafe { &Event(event) })
}

fn cache_native_event(context voidptr, event engine.RetrievalEvent) {
	mut trace := unsafe { &CacheLogTrace(context) }
	match event.kind {
		.pkg_retrieve_start { trace.event('start', event.packages) }
		.pkg_retrieve_done { trace.event('done', 0) }
		.pkg_retrieve_failed { trace.event('failed', 0) }
		else {}
	}
}

fn cache_log_fixture(base string, scenario string, name string) ![]string {
	for directory in ['db', 'b'] { os.mkdir_all(os.join_path(base, directory))! }
	a := os.join_path(base, 'a')
	b := os.join_path(base, 'b')
	if scenario !in ['missing-directory', 'file-directory', 'symlink-directory', 'no-directories'] {
		os.mkdir(a)!
	}
	match scenario {
		'hit-first', 'signed-hit', 'signed-missing', 'optional-signature', 'signature-failure' {
			os.write_file(os.join_path(a, name), 'cached')!
			if scenario == 'signed-hit' {
				os.write_file(os.join_path(a, name + '.sig'), 'signature')!
			}
		}
		'hit-second' { os.write_file(os.join_path(b, name), 'cached')! }
		'directory-entry' {
			os.mkdir(os.join_path(a, name))!
			os.write_file(os.join_path(b, name), 'cached')!
		}
		'fifo-entry' {
			path := os.join_path(a, name)
			assert C.mkfifo(unsafe { &char(path.str) }, 0o600) == 0
			os.write_file(os.join_path(b, name), 'cached')!
		}
		'symlink-entry', 'dangling-entry', 'loop-entry' {
			target := match scenario {
				'symlink-entry' { os.join_path(b, name) }
				'dangling-entry' { 'absent' }
				else { name }
			}
			os.symlink(target, os.join_path(a, name))!
			os.write_file(os.join_path(b, name), 'cached')!
		}
		'readonly-directory' { os.chmod(a, 0o555)! }
		'unsearchable-directory' {
			os.chmod(a, 0)!
			os.write_file(os.join_path(b, name), 'cached')!
		}
		'file-directory' { os.write_file(a, 'not a directory')! }
		'symlink-directory' { os.symlink(b, a)! }
		else {}
	}
	return if scenario == 'no-directories' {
		[]string{}
	} else if scenario == 'nested-directory' {
		[os.join_path(a, 'new', 'cache'), b]
	} else {
		[a, b]
	}
}

fn cache_log_cleanup(base string) {
	a := os.join_path(base, 'a')
	if os.exists(a) { os.chmod(a, 0o755) or { eprintln(err) } }
}

fn test_cache_diagnostics_and_guarded_fallback_through_core_and_public_api() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-cache-log-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	saved := os.getenv_opt('TMPDIR')
	assert os.unsetenv('TMPDIR') == 0
	defer {
		if value := saved {
			assert os.setenv('TMPDIR', value, true) == 0
		} else {
			assert os.unsetenv('TMPDIR') == 0
		}
	}
	scenarios := ['hit-first', 'hit-second', 'miss', 'directory-entry', 'fifo-entry', 'symlink-entry',
		'dangling-entry', 'loop-entry', 'missing-directory', 'nested-directory', 'readonly-directory',
		'unsearchable-directory', 'file-directory', 'symlink-directory', 'no-directories',
		'fetch-failure', 'output-disappears', 'signed-hit', 'signed-missing', 'optional-signature',
		'signature-failure']
	for scenario in scenarios {
		name := 'cache-${rand.ulid()}.pkg.tar'
		urls := if scenario == 'no-directories' { []string{} } else { ['custom://fixture/' + name] }
		level := if scenario == 'optional-signature' {
			3
		} else if scenario.starts_with('signed-') || scenario == 'signature-failure' {
			1
		} else {
			0
		}
		mut expected_items := []string{}
		mut expected_paths := []string{}
		mut expected_code := 0
		for backend in ['reference', 'core', 'public'] {
			root := os.join_path(base, scenario, backend)
			directories := cache_log_fixture(root, scenario, name)!
			defer { cache_log_cleanup(root) }
			mut trace := &CacheLogTrace{
				base:           root
				name:           name
				fail:           scenario == 'fetch-failure'
				fail_signature: scenario in [
					'optional-signature',
					'signature-failure',
				]
				remove_on_done: scenario == 'output-disappears'
			}
			mut paths := []string{}
			mut code := 0
			if backend == 'reference' {
				handle := initialize('/', os.join_path(root, 'db'))!
				defer { handle.release() or { eprintln(err) } }
				for directory in directories { handle.option_add_cachedir(directory)! }
				handle.option_set_remote_file_siglevel(unsafe { SigLevel(level) })!
				handle.option_set_fetchcb(cache_reference_fetch, trace)!
				handle.option_set_eventcb(cache_reference_event, trace)!
				state := C.v_alpm_reference_log_install(handle, cache_reference_log, trace)
				defer { C.v_alpm_reference_log_remove(handle, state) }
				input := cache_reference_strings(urls)
				defer { input.free() }
				if files := handle.fetch_pkgurl(input) {
					paths = files.strs().map(trace.normalized(it).clone())
					files.free_inner(C.free)
					files.free()
				} else {
					code = int(handle.errno())
				}
			} else if backend == 'core' {
				mut handle := engine.initialize('/', os.join_path(root, 'db'))!
				defer { handle.release() or { eprintln(err) } }
				for directory in directories { handle.add_string_list(.cache_dirs, directory)! }
				handle.set_integer_option(.remote_file_siglevel, level)!
				handle.set_fetch_callback(cache_native_fetch, trace)!
				handle.set_retrieval_callback(cache_native_event, trace)!
				handle.set_log_callback(cache_native_log, trace)!
				if files := handle.fetch_package_urls(urls) {
					paths = files.map(trace.normalized(it))
				} else {
					code = int(handle.errno())
				}
			} else {
				handle := facade.initialize('/', os.join_path(root, 'db'))!
				defer { handle.release() or { eprintln(err) } }
				for directory in directories { handle.option_add_cachedir(directory)! }
				handle.option_set_remote_file_siglevel(unsafe { facade.SigLevel(level) })!
				handle.option_set_fetchcb(cache_reference_fetch, trace)!
				handle.option_set_eventcb(cache_public_event, trace)!
				handle.option_set_logcb_line(cache_public_log, trace)!
				input := cache_public_strings(urls)
				defer { input.free() }
				if files := handle.fetch_pkgurl(input) {
					paths = files.strs().map(trace.normalized(it).clone())
					files.free_inner(C.free)
					files.free()
				} else {
					code = int(handle.errno())
				}
			}
			if backend == 'reference' {
				expected_items = trace.items.clone()
				expected_paths = paths.clone()
				expected_code = code
			} else {
				if scenario == 'file-directory' {
					// makepath accepts EEXIST for a file; native selection rechecks the destination.
					assert expected_code == int(Errno.retrieve)
					assert expected_items.contains('log:4:using cachedir: BASE/a/\n')
					assert code == 0
					assert paths == ['BASE/b/${name}']
					assert trace.items.contains('log:4:using cachedir: BASE/b/\n')
					assert trace.items.contains(expected_items[0])
					assert os.read_file(os.join_path(root, 'a'))! == 'not a directory'
					assert os.read_file(os.join_path(root, 'b', name))! == 'payload'
				} else {
					assert trace.items == expected_items, '${scenario}/${backend}:\n${trace.items}\n!=\n${expected_items}'
					assert paths == expected_paths, '${scenario}/${backend}'
					assert code == expected_code, '${scenario}/${backend}: ${code} != ${expected_code}'
				}
			}
		}
	}
}

fn cache_size_fixture(root string, scenario string) ! {
	for directory in ['db/sync', 'a', 'b'] { os.mkdir_all(os.join_path(root, directory))! }
	archivefixtures.write(os.join_path(root, 'db', 'sync', 'core.db'), [archivefixtures.Entry{
		name: 'app-1-1/desc'
		text: '%NAME%\napp\n\n%VERSION%\n1-1\n\n%FILENAME%\nentry.pkg.tar\n\n%CSIZE%\n100\n\n'
	}], false)!
	a := os.join_path(root, 'a', 'entry.pkg.tar')
	b := os.join_path(root, 'b', 'entry.pkg.tar')
	match scenario {
		'whole-first' { os.write_file(a, 'cached')! }
		'whole-second' { os.write_file(b, 'cached')! }
		'whole-directory' {
			os.mkdir(a)!
			os.write_file(b, 'cached')!
		}
		'whole-loop' {
			os.symlink('entry.pkg.tar', a)!
			os.write_file(b, 'cached')!
		}
		'partial-zero' { os.write_file(a + '.part', '')! }
		'partial-equal' { os.write_file_array(a + '.part', []u8{len: 100})! }
		'partial-larger' { os.write_file_array(a + '.part', []u8{len: 101})! }
		'partial-directory' { os.mkdir(a + '.part')! }
		'partial-fifo' {
			path := a + '.part'
			assert C.mkfifo(unsafe { &char(path.str) }, 0o600) == 0
		}
		'partial-symlink' {
			os.write_file_array(b + '.part', []u8{len: 15})!
			os.symlink(b + '.part', a + '.part')!
		}
		'partial-dangling' { os.symlink('absent', a + '.part')! }
		'partial-loop' { os.symlink('entry.pkg.tar.part', a + '.part')! }
		'partial', 'partial-remove', 'partial-resize' {
			os.write_file_array(a + '.part', []u8{len: 15})!
		}
		else {}
	}
}

fn test_download_sizes_cache_diagnostics_and_cached_results_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-cache-size-log-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for scenario in ['miss', 'whole-first', 'whole-second', 'whole-directory', 'whole-loop',
		'partial-zero', 'partial', 'partial-equal', 'partial-larger', 'partial-directory',
		'partial-fifo', 'partial-symlink', 'partial-dangling', 'partial-loop', 'partial-remove',
		'partial-resize'] {
		mut expected_items := []string{}
		mut expected_size := i64(-1)
		for backend in ['reference', 'core', 'public'] {
			root := os.join_path(base, scenario, backend)
			cache_size_fixture(root, scenario)!
			mut trace := &CacheLogTrace{
				base:           root
				partial_action: if scenario == 'partial-remove' {
					'remove'
				} else if scenario == 'partial-resize' {
					'resize'
				} else {
					''
				}
			}
			mut size := i64(-1)
			if backend == 'reference' {
				handle := initialize('/', os.join_path(root, 'db'))!
				defer { handle.release() or { eprintln(err) } }
				for directory in ['a', 'b'] {
					handle.option_add_cachedir(os.join_path(root, directory))!
				}
				db := handle.register_syncdb('core', 0)!
				pkg := db.get_pkg('app') or { return error('missing reference package') }
				state := C.v_alpm_reference_log_install(handle, cache_reference_log, trace)
				defer { C.v_alpm_reference_log_remove(handle, state) }
				size = pkg.download_size()
				count := trace.items.len
				os.write_file(os.join_path(root, 'b', 'entry.pkg.tar'), 'changed')!
				assert pkg.download_size() == size
				assert trace.items.len == count
			} else if backend == 'core' {
				mut handle := engine.initialize('/', os.join_path(root, 'db'))!
				defer { handle.release() or { eprintln(err) } }
				for directory in ['a', 'b'] {
					handle.add_string_list(.cache_dirs, os.join_path(root, directory))!
				}
				mut db := handle.register_syncdb('core', 0)!
				mut pkg := db.get_pkg('app') or { return error('missing core package') }
				handle.set_log_callback(cache_native_log, trace)!
				size = handle.package_download_size(mut pkg)!
				count := trace.items.len
				os.write_file(os.join_path(root, 'b', 'entry.pkg.tar'), 'changed')!
				assert handle.package_download_size(mut pkg)! == size
				assert trace.items.len == count
			} else {
				handle := facade.initialize('/', os.join_path(root, 'db'))!
				defer { handle.release() or { eprintln(err) } }
				for directory in ['a', 'b'] {
					handle.option_add_cachedir(os.join_path(root, directory))!
				}
				db := handle.register_syncdb('core', 0)!
				pkg := db.get_pkg('app') or { return error('missing public package') }
				handle.option_set_logcb_line(cache_public_log, trace)!
				size = pkg.download_size()
				count := trace.items.len
				os.write_file(os.join_path(root, 'b', 'entry.pkg.tar'), 'changed')!
				assert pkg.download_size() == size
				assert trace.items.len == count
			}
			if backend == 'reference' {
				expected_items = trace.items.clone()
				expected_size = size
			} else {
				assert size == expected_size, '${scenario}/${backend}: ${size} != ${expected_size}'
				assert trace.items == expected_items, '${scenario}/${backend}:\n${trace.items}\n!=\n${expected_items}'
			}
		}
	}
}
