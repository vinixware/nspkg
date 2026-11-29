module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import compress.gzip
import os

#include "@DIR/../reference_log.h"

type PackageLoadLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, PackageLoadLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

struct PackageLoadTrace {
	base  string
	fault string
mut:
	items      []string
	did_close  bool
	did_mutate bool
}

fn (mut trace PackageLoadTrace) log(level u32, message string) {
	if level == 4 && (message.starts_with('returning error ') || message.starts_with('got error ')) {
		return
	}
	mut normalized := message.replace(trace.base, 'BASE')
	// libarchive embeds the process-local descriptor number in directory read errors.
	if normalized.contains(': Error reading fd ') {
		marker := ': Error reading fd '
		at := normalized.index(marker) or { panic('missing descriptor marker') }
		number := normalized[at + marker.len..].trim_right('\n')
		assert number != '' && number.bytes().all(it.is_digit())
		normalized = normalized[..at + marker.len] + '<archive fd>\n'
	}
	trace.items << 'log:${level}:' + normalized
	if !trace.did_mutate && trace.fault in ['replace-before-open', 'vanish-before-open'] && level == 4 && message.starts_with('opening archive ') {
		path := os.join_path(trace.base, 'app.pkg.tar')
		if trace.fault == 'vanish-before-open' {
			os.rm(path) or { assert false, err.msg() }
		} else {
			bytes := archivefixtures.tar_bytes([
				archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = changed\npkgver = 2-1\npkgdesc = replacement\n' },
				archivefixtures.Entry{ name: 'usr/replaced', text: 'p'.repeat(8192) },
			])
			os.write_file_array(path, bytes) or { assert false, err.msg() }
		}
		trace.did_mutate = true
		trace.items << 'mutated-archive'
	}
	if !trace.did_close && ((trace.fault in ['stream-error', 'stream-error-before-name'] && level == 2 && message.contains("unknown key 'future'")) || (trace.fault == 'mtree-stream-error' && level == 4 && message.starts_with('found mtree for package '))) {
		for name in os.ls('/proc/self/fd') or {
			assert false, err.msg()
			[]string{}
		} {
			target := os.readlink('/proc/self/fd/' + name) or { continue }
			if target == os.join_path(trace.base, 'app.pkg.tar') {
				assert C.close(i32(name.int())) == 0
				trace.did_close = true
				trace.items << 'closed-archive'
				break
			}
		}
		assert trace.did_close
	}
}

fn package_load_reference_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &PackageLoadTrace(context) }
	trace.log(level, unsafe { cstring_to_vstring(message) })
}

fn package_load_public_log(context voidptr, level facade.LogLevel, message &u8) {
	mut trace := unsafe { &PackageLoadTrace(context) }
	trace.log(u32(level), unsafe { cstring_to_vstring(message) })
}

fn package_load_core_log(context voidptr, level engine.LogLevel, message string) {
	mut trace := unsafe { &PackageLoadTrace(context) }
	trace.log(u32(level), message)
}

fn package_load_entries(scenario string) []archivefixtures.Entry {
	base := 'pkgname = app\npkgver = 1-1\n'
	text := match scenario {
		'unknown-before' { 'future = value\n' + base }
		'unknown-after' { base + 'future = value\n' }
		'syntax-before' { 'invalid\n' + base }
		'syntax-after' { base + 'broken=value\n' }
		'empty-value' { base + 'pkgdesc = \n' }
		'final-value' { base + 'pkgdesc = final description' }
		'whitespace' { base + ' pkgdesc = ignored\npkgdesc  = ignored\n' }
		'comments' { '# comment\n\n' + base + '# ending\n' }
		'crlf' { base + 'pkgdesc = value\r\n' }
		'nul' { base + 'pkgdesc = value\x00ignored\n' }
		'missing-name' { 'pkgver = 1-1\n' }
		'empty-name' { 'pkgname = \npkgver = 1-1\n' }
		'missing-version' { 'pkgname = app\n' }
		'empty-version' { 'pkgname = app\npkgver = \n' }
		'no-release' { 'pkgname = app\npkgver = 1\n' }
		'multiple-release' { 'pkgname = app\npkgver = 1-2-3\n' }
		'version-path' { 'pkgname = app\npkgver = 1/a-1\n' }
		'name-dot' { 'pkgname = .bad\npkgver = 1-1\n' }
		'name-long' { 'pkgname = ' + 'a'.repeat(253) + '\npkgver = 1-1\n' }
		'data-invalid' { base + 'future = value\nxdata = invalid\n' }
		'long-line' { base + 'pkgdesc = ' + 'x'.repeat(512 * 1024) + '\n' }
		'stream-error' { base + 'future = value\npkgdesc = ' + 'd'.repeat(256 * 1024) + '\n' }
		'stream-error-before-name' {
			'future = value\npkgdesc = ' + 'd'.repeat(256 * 1024) + '\n' + base
		}
		'duplicate-key' { base + 'pkgdesc = first\npkgdesc = second\ngroup = one\ngroup = two\n' }
		else { base + 'pkgdesc = a description\n' }
	}
	mut entries := []archivefixtures.Entry{}
	if scenario == 'no-metadata' {
		return [archivefixtures.Entry{ name: 'usr/file', text: 'payload' }]
	}
	if scenario == 'payload-first' {
		entries << archivefixtures.Entry{ name: 'etc/first', text: 'first' }
	}
	entries << archivefixtures.Entry{ name: '.PKGINFO', text: text }
	if scenario == 'duplicate-info' {
		entries << archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgdesc = replacement\n' }
	}
	if scenario in ['mtree', 'mtree-gzip', 'mtree-invalid', 'mtree-stream-error'] {
		mtree := '#mtree\n./.INSTALL type=file size=0 mode=0644\n./usr type=dir mode=0755\n./usr/file type=file size=7 mode=0644\n'
		entries << archivefixtures.Entry{
			name: '.MTREE'
			text: if scenario == 'mtree-invalid' {
				'invalid mtree'
			} else if scenario == 'mtree-stream-error' {
				'#mtree\n#' + 'x'.repeat(256 * 1024) + '\n./usr/file type=file size=7 mode=0644\n'
			} else if scenario == 'mtree-gzip' {
				gzip.compress(mtree.bytes()) or { panic(err) }.bytestr()
			} else {
				mtree
			}
		}
	}
	entries << [
		archivefixtures.Entry{ name: '.INSTALL', text: 'post_install() { :; }' },
		archivefixtures.Entry{ name: 'usr', directory: true },
		archivefixtures.Entry{ name: 'usr/file', text: 'payload' },
	]
	return entries
}

fn package_load_fixture(root string, scenario string, compressed bool) !string {
	os.mkdir_all(root)!
	path := os.join_path(root, 'app.pkg.tar')
	match scenario {
		'empty-path' { return '' }
		'missing' {}
		'dangling' { os.symlink('absent', path)! }
		'loop' { os.symlink('app.pkg.tar', path)! }
		'directory' { os.mkdir(path)! }
		'empty' { os.write_file(path, '')! }
		'garbage' { os.write_file(path, '\xff\x00invalid-archive')! }
		else {
			archivefixtures.write(path, package_load_entries(scenario), compressed)!
			if scenario == 'unreadable' { os.chmod(path, 0)! }
			if scenario == 'header-truncated' {
				bytes := os.read_bytes(path)!
				os.write_file_array(path, bytes[..1124])!
			}
			if scenario == 'data-truncated' {
				bytes := archivefixtures.tar_bytes([archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = app\npkgver = 1-1\npkgdesc = ' + 'x'.repeat(4096) + '\n' }])
				os.write_file_array(path, bytes[..612])!
			}
		}
	}
	return if scenario == 'nul-path' { path + '\x00ignored' } else { path }
}

fn package_load_reference(root string, path string, full bool, prior bool, scenario string) ![]string {
	handle := initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	mut trace := &PackageLoadTrace{ base: root, fault: scenario }
	state := C.v_alpm_reference_log_install(handle, package_load_reference_log, trace)
	defer { C.v_alpm_reference_log_remove(handle, state) }
	if pkg := handle.pkg_load(path, if full { 1 } else { 0 }, 0) {
		code := int(handle.errno())
		trace.items << 'result:${code}:${pkg.get_name()}:${pkg.get_version()}:${pkg.get_desc()}:${pkg.has_scriptlet()}:${pkg.get_size()}:' + pkg.get_groups().strs().join(',') + ':' + pkg.get_files().names().join(',')
		pkg.free_pkg()!
	} else {
		trace.items << 'error:${int(handle.errno())}'
	}
	assert trace.did_close == (scenario in ['stream-error', 'stream-error-before-name'] || (scenario == 'mtree-stream-error' && full))
	assert trace.did_mutate == (scenario in ['replace-before-open', 'vanish-before-open'])
	return trace.items.clone()
}

fn package_load_public(root string, path string, full bool, prior bool, scenario string) ![]string {
	handle := facade.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	mut trace := &PackageLoadTrace{ base: root, fault: scenario }
	handle.option_set_logcb_line(package_load_public_log, trace)!
	if pkg := handle.pkg_load(path, if full { 1 } else { 0 }, 0) {
		code := int(handle.errno())
		trace.items << 'result:${code}:${pkg.get_name()}:${pkg.get_version()}:${pkg.get_desc()}:${pkg.has_scriptlet()}:${pkg.get_size()}:' + pkg.get_groups().strs().join(',') + ':' + pkg.get_files().names().join(',')
		pkg.free_pkg()!
	} else {
		trace.items << 'error:${int(handle.errno())}'
	}
	assert trace.did_close == (scenario in ['stream-error', 'stream-error-before-name'] || (scenario == 'mtree-stream-error' && full))
	assert trace.did_mutate == (scenario in ['replace-before-open', 'vanish-before-open'])
	return trace.items.clone()
}

fn package_load_core(root string, path string, full bool, prior bool, scenario string) ![]string {
	mut handle := engine.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	mut trace := &PackageLoadTrace{ base: root, fault: scenario }
	handle.set_log_callback(package_load_core_log, trace)!
	if pkg := handle.load_package(path, full, 0) {
		code := int(handle.errno())
		trace.items << 'result:${code}:${pkg.name}:${pkg.version}:${pkg.desc}:${pkg.scriptlet}:${pkg.size}:' + pkg.groups.join(',') + ':' + pkg.files.map(it.name).join(',')
	} else {
		trace.items << 'error:${int(handle.errno())}'
	}
	assert trace.did_close == (scenario in ['stream-error', 'stream-error-before-name'] || (scenario == 'mtree-stream-error' && full))
	assert trace.did_mutate == (scenario in ['replace-before-open', 'vanish-before-open'])
	return trace.items.clone()
}

fn test_package_load_messages_errors_and_metadata_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-package-load-logs-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	previous := os.getwd()
	os.chdir(base)!
	defer { os.chdir(previous) or { eprintln(err) } }
	mut mismatches := []string{}
	for scenario in ['valid', 'unknown-before', 'unknown-after', 'syntax-before', 'syntax-after',
		'empty-value', 'final-value', 'whitespace', 'comments', 'crlf', 'nul', 'missing-name',
		'empty-name', 'missing-version', 'empty-version', 'no-release', 'multiple-release',
		'version-path', 'name-dot', 'name-long', 'data-invalid', 'long-line', 'duplicate-key',
		'no-metadata', 'payload-first', 'duplicate-info', 'mtree', 'mtree-gzip', 'mtree-invalid',
		'missing', 'dangling', 'loop', 'directory', 'empty', 'garbage', 'unreadable', 'header-truncated',
		'data-truncated', 'stream-error', 'stream-error-before-name', 'mtree-stream-error', 'empty-path',
		'nul-path', 'replace-before-open', 'vanish-before-open'] {
		for compressed in [false, true] {
			if compressed && scenario in ['header-truncated', 'data-truncated', 'stream-error',
				'stream-error-before-name', 'mtree-stream-error'] {
				continue
			}
			for full in [false, true] {
				for prior in [false, true] {
					mut expected := []string{}
					for backend in ['reference', 'core', 'public'] {
						root := os.join_path(base, scenario, compressed.str(), full.str(), prior.str(), backend)
						path := package_load_fixture(root, scenario, compressed)!
						result := match backend {
							'reference' {
								package_load_reference(root, path, full, prior, scenario)!
							}
							'core' { package_load_core(root, path, full, prior, scenario)! }
							else { package_load_public(root, path, full, prior, scenario)! }
						}
						if backend == 'reference' {
							expected = result.clone()
						} else if result != expected {
							mismatches << '${scenario}/${compressed}/${full}/${prior}/${backend}:\n${result}\n!=\n${expected}'
						}
					}
				}
			}
		}
	}
	assert mismatches.len == 0, mismatches.join('\n')
}

fn test_owned_package_archive_descriptors_close_after_success_and_failure() ! {
	$if !linux {
		return
	}
	base := os.join_path(os.vtmp_dir(), 'alpm-package-load-fds-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for scenario in ['valid', 'garbage', 'data-invalid', 'header-truncated', 'data-truncated',
		'mtree-invalid'] {
		root := os.join_path(base, scenario)
		path := package_load_fixture(root, scenario, false)!
		mut handle := engine.initialize('/', root)!
		defer { handle.release() or { eprintln(err) } }
		handle.load_package(path, true, 0) or { assert scenario !in ['valid', 'mtree-invalid'] }
		before := os.ls('/proc/self/fd')!.len
		for _ in 0 .. 32 {
			if _ := handle.load_package(path, true, 0) {
				assert scenario in ['valid', 'mtree-invalid']
			} else {
				assert scenario !in ['valid', 'mtree-invalid']
			}
		}
		assert os.ls('/proc/self/fd')!.len == before, scenario
	}
}
