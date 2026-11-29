module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import os

#include "@DIR/../reference_log.h"

type SyncMetadataLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, SyncMetadataLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

struct SyncMetadataTrace {
	base string
mut:
	items         []string
	close_archive bool
	did_close     bool
}

fn (mut trace SyncMetadataTrace) log(level u32, message string) {
	// RET_ERR/GOTO_ERR identify the C source location rather than a cache diagnostic.
	if level == 4 && (message.starts_with('returning error ') || message.starts_with('got error ')) {
		return
	}
	trace.items << 'log:${level}:' + message.replace(trace.base, 'BASE')
	if trace.close_archive && level == 2 && message.starts_with("app: unknown key '%FUTURE%'") {
		for name in os.ls('/proc/self/fd') or {
			assert false, err.msg()
			[]string{}
		} {
			target := os.readlink('/proc/self/fd/' + name) or { continue }
			if target == os.join_path(trace.base, 'sync/core.db') {
				assert C.close(i32(name.int())) == 0
				trace.did_close = true
				trace.close_archive = false
				trace.items << 'closed-archive'
				break
			}
		}
		assert trace.did_close
	}
}

fn sync_metadata_reference_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &SyncMetadataTrace(context) }
	trace.log(level, unsafe { cstring_to_vstring(message) })
}

fn sync_metadata_public_log(context voidptr, level facade.LogLevel, message &u8) {
	mut trace := unsafe { &SyncMetadataTrace(context) }
	trace.log(u32(level), unsafe { cstring_to_vstring(message) })
}

fn sync_metadata_core_log(context voidptr, level engine.LogLevel, message string) {
	mut trace := unsafe { &SyncMetadataTrace(context) }
	trace.log(u32(level), message)
}

fn sync_metadata_entries(scenario string) []archivefixtures.Entry {
	mut text := match scenario {
		'name-mismatch' { '%NAME%\nother\n\n' }
		'version-mismatch' { '%VERSION%\n2-9\n\n' }
		'filename-dot' { '%FILENAME%\n.hidden\n\n' }
		'filename-path' { '%FILENAME%\nfoo/bar\n\n' }
		'filename-long' { '%FILENAME%\n' + 'f'.repeat(4097) + '\n\n' }
		'unknown-key' { '%FUTURE%\na\nb\n\n%DESC%\na description\n\n' }
		'unknown-empty' { '%FUTURE%\n\n%DESC%\na description\n\n' }
		'unknown-eof' { '%FUTURE%\na\n' }
		'scalar-missing' { '%DESC%\n' }
		'scalar-empty' { '%DESC%\n\n' }
		'scalar-final' { '%DESC%\nlast value' }
		'list-eof' { '%GROUPS%\ntools\n' }
		'list-final' { '%GROUPS%\ntools' }
		'data-invalid' { '%DATA%\nvalid=yes\ninvalid\n\n' }
		'data-valid' { '%DATA%\nvalid=yes\n\n' }
		'crlf' { '%DESC%\r\nvalue\r\n\r\n' }
		'nul' { '%DESC%\nvalue\x00ignored\n\n' }
		'duplicate-scalar' { '%DESC%\nfirst\n\n%DESC%\nsecond\n\n' }
		'duplicate-list' { '%GROUPS%\none\n\n%GROUPS%\ntwo\n\n' }
		'files' { '%FILES%\nz/file\na/file\n\n' }
		'files-eof' { '%FILES%\na/file\n' }
		'long-line' { '%DESC%\n' + 'x'.repeat(512 * 1024) + '\n\n' }
		'fragmented-values' {
			'%DESC%\n' + 'd'.repeat(96 * 1024) + '\n\n%GROUPS%\n' + 'g'.repeat(80 * 1024) + '\nshort\n\n'
		}
		'fragmented-final' { '%DESC%\n' + 'd'.repeat(96 * 1024) }
		'stream-error' { '%FUTURE%\nx\n\n%DESC%\n' + 'd'.repeat(256 * 1024) + '\n\n' }
		'metadata-plus-header' { '%FILENAME%\n/illegal\n\n' }
		else { '%DESC%\na description\n\n%GROUPS%\ntools\n\n' }
	}
	mut entries := []archivefixtures.Entry{}
	match scenario {
		'unknown-file' { entries << archivefixtures.Entry{ name: 'app-1-1/future', text: text } }
		'root-file' { entries << archivefixtures.Entry{ name: 'app-1-1', text: text } }
		'invalid-entry' { entries << archivefixtures.Entry{ name: 'invalid/desc', text: text } }
		'multiple-errors' {
			entries << archivefixtures.Entry{ name: 'app-1-1/desc', text: '%NAME%\nwrong\n\n%FILENAME%\n/illegal\n\n' }
			entries << archivefixtures.Entry{ name: 'next-1-1/desc', text: '%VERSION%\nwrong\n\n%DATA%\ninvalid\n\n' }
		}
		'duplicate-package' {
			entries << archivefixtures.Entry{ name: 'app-1-1/desc', text: text }
			entries << archivefixtures.Entry{ name: 'app-2-1/desc', text: '%VERSION%\n2-1\n\n%DESC%\nsecond\n\n' }
		}
		else { entries << archivefixtures.Entry{ name: 'app-1-1/desc', text: text } }
	}
	entries << archivefixtures.Entry{ name: 'zlast-1-1/desc', text: '%DESC%\nlast package\n\n' }
	return entries
}

fn sync_metadata_reference(root string, prior bool, fault bool) ![]string {
	handle := initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	db := handle.register_syncdb('core', 0)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	mut trace := &SyncMetadataTrace{ base: root, close_archive: fault }
	state := C.v_alpm_reference_log_install(handle, sync_metadata_reference_log, trace)
	defer { C.v_alpm_reference_log_remove(handle, state) }
	for attempt in 0 .. 2 {
		trace.items << 'call:${attempt}'
		mut names := []string{}
		mut result_code := 0
		if values := db.get_pkgcache() {
			result_code = int(handle.errno())
			for pkg in values.pkgs() {
				names << '${pkg.get_name()}:${pkg.get_version()}:${pkg.get_desc()}:${pkg.get_filename()}:' + pkg.get_groups().strs().join(',') + ':' + pkg.get_files().names().join(',')
			}
		} else {
			result_code = int(handle.errno())
		}
		trace.items << 'result:${result_code}:${names}'
	}
	assert trace.did_close == fault
	return trace.items.clone()
}

fn sync_metadata_public(root string, prior bool, fault bool) ![]string {
	handle := facade.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	db := handle.register_syncdb('core', 0)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	mut trace := &SyncMetadataTrace{ base: root, close_archive: fault }
	handle.option_set_logcb_line(sync_metadata_public_log, trace)!
	for attempt in 0 .. 2 {
		trace.items << 'call:${attempt}'
		mut names := []string{}
		mut result_code := 0
		if values := db.get_pkgcache() {
			result_code = int(handle.errno())
			for pkg in values.pkgs() {
				names << '${pkg.get_name()}:${pkg.get_version()}:${pkg.get_desc()}:${pkg.get_filename()}:' + pkg.get_groups().strs().join(',') + ':' + pkg.get_files().names().join(',')
			}
		} else {
			result_code = int(handle.errno())
		}
		trace.items << 'result:${result_code}:${names}'
	}
	assert trace.did_close == fault
	return trace.items.clone()
}

fn sync_metadata_core(root string, prior bool, fault bool) ![]string {
	mut handle := engine.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	mut db := handle.register_syncdb('core', 0)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	mut trace := &SyncMetadataTrace{ base: root, close_archive: fault }
	handle.set_log_callback(sync_metadata_core_log, trace)!
	for attempt in 0 .. 2 {
		trace.items << 'call:${attempt}'
		mut names := []string{}
		mut result_code := 0
		if values := db.package_cache() {
			result_code = int(handle.errno())
			for pkg in values {
				names << '${pkg.name}:${pkg.version}:${pkg.desc}:${pkg.filename}:' + pkg.groups.join(',') + ':' + pkg.files.map(it.name).join(',')
			}
		} else {
			result_code = int(handle.errno())
		}
		trace.items << 'result:${result_code}:${names}'
	}
	assert trace.did_close == fault
	return trace.items.clone()
}

fn test_sync_metadata_messages_and_results_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-sync-metadata-logs-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut mismatches := []string{}
	for scenario in ['valid', 'name-mismatch', 'version-mismatch', 'filename-dot', 'filename-path',
		'filename-long', 'unknown-key', 'unknown-empty', 'unknown-eof', 'scalar-missing', 'scalar-empty',
		'scalar-final', 'list-eof', 'list-final', 'data-invalid', 'data-valid', 'crlf', 'nul',
		'duplicate-scalar', 'duplicate-list', 'files', 'files-eof', 'long-line', 'unknown-file',
		'root-file', 'invalid-entry', 'multiple-errors', 'duplicate-package', 'fragmented-values',
		'fragmented-final', 'stream-error', 'header-truncated', 'metadata-plus-header'] {
		for compressed in [false, true] {
			if compressed && scenario in ['stream-error', 'header-truncated', 'metadata-plus-header'] {
				continue
			}
			for prior in [false, true] {
				mut expected := []string{}
				for backend in ['reference', 'core', 'public'] {
					root := os.join_path(base, scenario, compressed.str(), prior.str(), backend)
					os.mkdir_all(os.join_path(root, 'sync'))!
					archivefixtures.write(os.join_path(root, 'sync/core.db'), sync_metadata_entries(scenario), compressed)!
					if scenario in ['header-truncated', 'metadata-plus-header'] {
						path := os.join_path(root, 'sync/core.db')
						bytes := os.read_bytes(path)!
						os.write_file_array(path, bytes[..1124])!
					}
					result := match backend {
						'reference' {
							sync_metadata_reference(root, prior, scenario == 'stream-error')!
						}
						'core' { sync_metadata_core(root, prior, scenario == 'stream-error')! }
						else { sync_metadata_public(root, prior, scenario == 'stream-error')! }
					}
					if backend == 'reference' {
						expected = result.clone()
					} else if result != expected {
						mismatches << '${scenario}/${compressed}/${prior}/${backend}:\n${result}\n!=\n${expected}'
					}
				}
			}
		}
	}
	assert mismatches.len == 0, mismatches.join('\n')
}
