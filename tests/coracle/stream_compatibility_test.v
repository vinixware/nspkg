module coracle

import nspkg as facade
import nspkg.tests.archivefixtures
import compress.gzip
import crypto.sha256
import os

#include "@DIR/../reference_log.h"

type StreamLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, StreamLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

struct StreamTrace {
	root string
mut:
	items []string
}

fn (mut trace StreamTrace) log(level u32, message string) {
	if level == 4 && (message.starts_with('returning error ') || message.starts_with('got error ')) {
		return
	}
	mut text := message.replace(trace.root, 'ROOT')
	if text.contains(': Error reading fd ') {
		at := text.index(': Error reading fd ') or { return }
		text = text[..at] + ': Error reading fd <fd>\n'
	}
	trace.items << 'log:${level}:' + text
}

fn stream_reference_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &StreamTrace(context) }
	trace.log(level, unsafe { cstring_to_vstring(message) })
}

fn stream_public_log(context voidptr, level facade.LogLevel, message &u8) {
	stream_reference_log(context, u32(level), message)
}

fn stream_close_fd(path string) !bool {
	for name in os.ls('/proc/self/fd')! {
		if os.readlink('/proc/self/fd/' + name) or { continue } == path {
			assert C.close(i32(name.int())) == 0
			return true
		}
	}
	return false
}

fn stream_assert_closed(root string) ! {
	$if linux {
		for name in os.ls('/proc/self/fd')! {
			path := os.readlink('/proc/self/fd/' + name) or { continue }
			assert !path.starts_with(root + '/'), 'stream descriptor left open: ${path}'
		}
	}
}

fn stream_fixture(root string, scenario string, mtree bool) ! {
	entry := os.join_path(root, 'db/local/app-1-1')
	os.mkdir_all(entry)!
	os.mkdir_all(os.join_path(root, 'db/sync'))!
	os.write_file(os.join_path(root, 'db/local/ALPM_DB_VERSION'), '9\n')!
	os.write_file(os.join_path(entry, 'desc'), '%NAME%\napp\n\n%VERSION%\n1-1\n\n')!
	archivefixtures.write(os.join_path(root, 'db/sync/core.db'), [archivefixtures.Entry{ name: 'app-1-1/desc', text: '%NAME%\napp\n\n%VERSION%\n1-1\n\n%FILENAME%\napp.pkg.tar\n\n' }], false)!
	text := if scenario == 'fd-error' {
		'x'.repeat(65536)
	} else if scenario == 'empty' {
		''
	} else {
		'one\n'
	}
	mut entries := [archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = app\npkgver = 1-1\n' }]
	if scenario != 'missing' { entries << archivefixtures.Entry{ name: '.CHANGELOG', text: text } }
	archivefixtures.write(os.join_path(root, 'app.pkg.tar'), entries, false)!
	path := os.join_path(entry, if mtree { 'mtree' } else { 'changelog' })
	if scenario == 'missing' { return }
	if scenario == 'directory' {
		os.mkdir(path)!
		return
	}
	if mtree {
		data := if scenario == 'invalid' {
			'not an mtree'
		} else if scenario == 'empty' {
			''
		} else if scenario == 'bad-entry' {
			'#mtree\n./item type=bogus\n'
		} else {
			'#mtree\n./item type=file size=7\n'
		}
		if scenario == 'gzip' {
			os.write_file_array(path, gzip.compress(data.bytes())!)!
		} else {
			os.write_file(path, data)!
		}
	} else {
		os.write_file(path, text)!
	}
	if scenario == 'unreadable' { os.chmod(path, 0)! }
}

fn stream_reference(root string, origin string, scenario string, prior bool, mtree bool) ![]string {
	handle := initialize('/', os.join_path(root, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	mut pkg := &Package(unsafe { nil })
	if origin == 'file' {
		pkg = handle.pkg_load(os.join_path(root, 'app.pkg.tar'), 0, 0)!
	} else if origin == 'local' {
		db := handle.get_localdb()!
		found := db.get_pkg('app') or { return error('missing local package') }
		pkg = found
	} else {
		db := handle.register_syncdb('core', 0)!
		found := db.get_pkg('app') or { return error('missing sync package') }
		pkg = found
	}
	defer { if origin == 'file' { pkg.free_pkg() or { eprintln(err) } } }
	mut trace := &StreamTrace{ root: root }
	state := C.v_alpm_reference_log_install(handle, stream_reference_log, trace)
	defer { C.v_alpm_reference_log_remove(handle, state) }
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	if origin == 'file' && scenario.starts_with('package-') {
		path := os.join_path(root, 'app.pkg.tar')
		os.rm(path)!
		if scenario == 'package-directory' {
			os.mkdir(path)!
		} else if scenario == 'package-corrupt' {
			os.write_file(path, 'invalid archive')!
		}
	}
	if mtree {
		archive := pkg.mtree_open()
		trace.items << 'open:${archive != unsafe { nil }}:${int(handle.errno())}'
		if archive != unsafe { nil } {
			mut entry := &C.Archive_entry(unsafe { nil })
			for _ in 0 .. 8 {
				if prior {
					if _ := handle.register_syncdb('', 0) {
						assert false
					}
				}
				if scenario == 'legacy' {
					if _ := pkg.mtree_next(archive, entry) {
						trace.items << 'legacy:ok:${int(handle.errno())}'
						continue
					} else {
						trace.items << 'legacy:error:${err.code()}:${int(handle.errno())}'
						break
					}
				}
				if next := pkg.mtree_step(archive, &entry) {
					trace.items << 'next:${next}:${int(handle.errno())}'
					if !next { break }
				} else {
					trace.items << 'next-error:${err.code()}:${int(handle.errno())}:${err.msg()}'
					break
				}
			}
			if prior {
				if _ := handle.register_syncdb('', 0) {
					assert false
				}
			}
			if _ := pkg.mtree_close(archive) {
				trace.items << 'close:ok:${int(handle.errno())}'
			} else {
				trace.items << 'close:error:${err.code()}:${int(handle.errno())}'
			}
		}
		return trace.items
	}
	stream := pkg.changelog_open()
	trace.items << 'open:${stream != unsafe { nil }}:${int(handle.errno())}'
	if stream == unsafe { nil } { return trace.items }
	if origin == 'local' && scenario == 'append' {
		os.write_file(os.join_path(root, 'db/local/app-1-1/changelog'), 'one\ntwo\n')!
	}
	if scenario == 'fd-error' {
		target := if origin == 'local' {
			os.join_path(root, 'db/local/app-1-1/changelog')
		} else {
			os.join_path(root, 'app.pkg.tar')
		}
		trace.items << 'closed-fd:${stream_close_fd(target)!}'
	}
	mut data := []u8{}
	mut buffer := []u8{len: 4096}
	for _ in 0 .. 40 {
		if prior {
			if _ := handle.register_syncdb('', 0) {
				assert false
			}
		}
		count := pkg.changelog_read(buffer.data, uint(buffer.len), stream)
		trace.items << 'read:${count}:${int(handle.errno())}'
		assert count <= uint(buffer.len)
		if count == 0 { break }
		data << buffer[..int(count)]
	}
	trace.items << 'data:${data.len}:${sha256.sum(data).hex()}'
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	if _ := pkg.changelog_close(stream) {
		trace.items << 'close:ok:${int(handle.errno())}'
	} else {
		trace.items << 'close:error:${err.code()}:${int(handle.errno())}'
	}
	return trace.items
}

fn stream_public(root string, origin string, scenario string, prior bool, mtree bool) ![]string {
	handle := facade.initialize('/', os.join_path(root, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	mut pkg := &facade.Package(unsafe { nil })
	if origin == 'file' {
		pkg = handle.pkg_load(os.join_path(root, 'app.pkg.tar'), 0, 0)!
	} else if origin == 'local' {
		db := handle.get_localdb()!
		found := db.get_pkg('app') or { return error('missing local package') }
		pkg = found
	} else {
		db := handle.register_syncdb('core', 0)!
		found := db.get_pkg('app') or { return error('missing sync package') }
		pkg = found
	}
	defer { if origin == 'file' { pkg.free_pkg() or { eprintln(err) } } }
	mut trace := &StreamTrace{ root: root }
	handle.option_set_logcb_line(stream_public_log, trace)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	if origin == 'file' && scenario.starts_with('package-') {
		path := os.join_path(root, 'app.pkg.tar')
		os.rm(path)!
		if scenario == 'package-directory' {
			os.mkdir(path)!
		} else if scenario == 'package-corrupt' {
			os.write_file(path, 'invalid archive')!
		}
	}
	if mtree {
		archive := pkg.mtree_open()
		trace.items << 'open:${archive != unsafe { nil }}:${int(handle.errno())}'
		if archive != unsafe { nil } {
			mut entry := &C.Archive_entry(unsafe { nil })
			for _ in 0 .. 8 {
				if prior {
					if _ := handle.register_syncdb('', 0) {
						assert false
					}
				}
				if scenario == 'legacy' {
					if _ := pkg.mtree_next(archive, entry) {
						trace.items << 'legacy:ok:${int(handle.errno())}'
						continue
					} else {
						trace.items << 'legacy:error:${err.code()}:${int(handle.errno())}'
						break
					}
				}
				if next := pkg.mtree_step(archive, &entry) {
					trace.items << 'next:${next}:${int(handle.errno())}'
					if !next { break }
				} else {
					trace.items << 'next-error:${err.code()}:${int(handle.errno())}:${err.msg()}'
					break
				}
			}
			if prior {
				if _ := handle.register_syncdb('', 0) {
					assert false
				}
			}
			if _ := pkg.mtree_close(archive) {
				trace.items << 'close:ok:${int(handle.errno())}'
			} else {
				trace.items << 'close:error:${err.code()}:${int(handle.errno())}'
			}
		}
		return trace.items
	}
	stream := pkg.changelog_open()
	trace.items << 'open:${stream != unsafe { nil }}:${int(handle.errno())}'
	if stream == unsafe { nil } { return trace.items }
	if origin == 'local' && scenario == 'append' {
		os.write_file(os.join_path(root, 'db/local/app-1-1/changelog'), 'one\ntwo\n')!
	}
	if scenario == 'fd-error' {
		target := if origin == 'local' {
			os.join_path(root, 'db/local/app-1-1/changelog')
		} else {
			os.join_path(root, 'app.pkg.tar')
		}
		trace.items << 'closed-fd:${stream_close_fd(target)!}'
	}
	mut data := []u8{}
	mut buffer := []u8{len: 4096}
	for _ in 0 .. 40 {
		if prior {
			if _ := handle.register_syncdb('', 0) {
				assert false
			}
		}
		count := pkg.changelog_read(buffer.data, uint(buffer.len), stream)
		trace.items << 'read:${count}:${int(handle.errno())}'
		assert count <= uint(buffer.len)
		if count == 0 { break }
		data << buffer[..int(count)]
	}
	trace.items << 'data:${data.len}:${sha256.sum(data).hex()}'
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	if _ := pkg.changelog_close(stream) {
		trace.items << 'close:ok:${int(handle.errno())}'
	} else {
		trace.items << 'close:error:${err.code()}:${int(handle.errno())}'
	}
	return trace.items
}

fn test_changelog_stream_data_errors_and_logs_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-changelog-streams-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut mismatches := []string{}
	for origin in ['local', 'file', 'sync'] {
		for scenario in ['valid', 'empty', 'missing', 'directory', 'unreadable', 'append', 'fd-error',
			'package-missing', 'package-directory', 'package-corrupt'] {
			$if !linux {
				if scenario == 'fd-error' { continue }
			}
			if origin != 'file' && scenario.starts_with('package-') { continue }
			if origin == 'file' && scenario in ['directory', 'unreadable'] { continue }
			for prior in [false, true] {
				old_root := os.join_path(base, origin, scenario, prior.str(), 'reference')
				new_root := os.join_path(base, origin, scenario, prior.str(), 'public')
				stream_fixture(old_root, scenario, false)!
				stream_fixture(new_root, scenario, false)!
				expected := stream_reference(old_root, origin, scenario, prior, false)!
				actual := stream_public(new_root, origin, scenario, prior, false)!
				stream_assert_closed(old_root)!
				stream_assert_closed(new_root)!
				if expected != actual {
					mismatches << '${origin}/${scenario}/${prior}:\n${actual}\n!=\n${expected}'
				}
			}
		}
	}
	assert mismatches.len == 0, mismatches.join('\n')
}

fn test_mtree_stream_open_next_errno_and_logs_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-mtree-streams-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut mismatches := []string{}
	for origin in ['local', 'file', 'sync'] {
		for scenario in ['valid', 'empty', 'missing', 'directory', 'unreadable', 'invalid', 'gzip',
			'bad-entry', 'legacy'] {
			for prior in [false, true] {
				old_root := os.join_path(base, origin, scenario, prior.str(), 'reference')
				new_root := os.join_path(base, origin, scenario, prior.str(), 'public')
				stream_fixture(old_root, scenario, true)!
				stream_fixture(new_root, scenario, true)!
				expected := stream_reference(old_root, origin, scenario, prior, true)!
				actual := stream_public(new_root, origin, scenario, prior, true)!
				stream_assert_closed(old_root)!
				stream_assert_closed(new_root)!
				if expected != actual {
					mismatches << '${origin}/${scenario}/${prior}:\n${actual}\n!=\n${expected}'
				}
			}
		}
	}
	assert mismatches.len == 0, mismatches.join('\n')
}
