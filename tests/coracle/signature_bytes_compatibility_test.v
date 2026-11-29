module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import os

#include "@DIR/../reference_log.h"

type SignatureBytesLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, SignatureBytesLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

struct SignatureBytesTrace {
	base string
mut:
	items []string
}

fn (mut trace SignatureBytesTrace) log(level u32, message string) {
	// cache diagnostics have their own oracle matrix.
	if level == 4 && !message.starts_with('found detached signature ') && !message.contains('" is not readable: ') {
		return
	}
	trace.items << '${level}:' + message.replace(trace.base, 'BASE')
}

fn signature_bytes_reference_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &SignatureBytesTrace(context) }
	trace.log(level, unsafe { cstring_to_vstring(message) })
}

fn signature_bytes_public_log(context voidptr, level facade.LogLevel, message &u8) {
	mut trace := unsafe { &SignatureBytesTrace(context) }
	trace.log(u32(level), unsafe { cstring_to_vstring(message) })
}

fn signature_bytes_core_log(context voidptr, level engine.LogLevel, message string) {
	mut trace := unsafe { &SignatureBytesTrace(context) }
	trace.log(u32(level), message)
}

fn signature_bytes_fixture(root string, scenario string) ! {
	os.mkdir_all(os.join_path(root, 'db', 'sync'))!
	os.mkdir_all(os.join_path(root, 'cache'))!
	embedded := match scenario {
		'embedded-valid' { 'YWJj' }
		'embedded-binary' { 'YWIAY2Q=' }
		'embedded-empty' { '' }
		'embedded-invalid', 'embedded-invalid-cached' { '?===' }
		else { '' }
	}
	field := if scenario.starts_with('embedded-') { '%PGPSIG%\n${embedded}\n\n' } else { '' }
	archivefixtures.write(os.join_path(root, 'db', 'sync', 'core.db'), [archivefixtures.Entry{
		name: 'app-1-1/desc'
		text: '%NAME%\napp\n\n%VERSION%\n1-1\n\n%FILENAME%\nentry.pkg.tar\n\n' + field
	}], false)!
	path := os.join_path(root, 'cache', 'entry.pkg.tar')
	if (!scenario.starts_with('embedded-') && scenario != 'package-missing') || scenario == 'embedded-invalid-cached' {
		os.write_file(path, 'cached')!
	}
	match scenario {
		'detached-binary', 'embedded-invalid-cached' { os.write_file(path + '.sig', 'ab\x00cd')! }
		'detached-empty' { os.write_file(path + '.sig', '')! }
		'detached-directory' { os.mkdir(path + '.sig')! }
		'detached-unreadable' {
			os.write_file(path + '.sig', 'ab\x00cd')!
			os.chmod(path + '.sig', 0)!
		}
		'detached-symlink', 'detached-symlink-unreadable' {
			os.write_file(os.join_path(root, 'signature'), 'ab\x00cd')!
			if scenario == 'detached-symlink-unreadable' {
				os.chmod(os.join_path(root, 'signature'), 0)!
			}
			os.symlink(os.join_path(root, 'signature'), path + '.sig')!
		}
		'detached-dangling' { os.symlink('absent', path + '.sig')! }
		'detached-loop' { os.symlink('entry.pkg.tar.sig', path + '.sig')! }
		else {}
	}
}

fn test_embedded_and_detached_signature_bytes_lengths_errors_and_logs_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-signature-bytes-parity-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for scenario in ['embedded-valid', 'embedded-binary', 'embedded-empty', 'embedded-invalid',
		'embedded-invalid-cached', 'package-missing', 'detached-binary', 'detached-empty',
		'detached-missing', 'detached-directory', 'detached-unreadable', 'detached-symlink',
		'detached-dangling', 'detached-loop', 'detached-symlink-unreadable'] {
		for prior_error in [false, true] {
			mut expected_data := []u8{}
			mut expected_length := uint(0)
			mut expected_code := 0
			mut expected_success := false
			mut expected_items := []string{}
			for backend in ['reference', 'core', 'public'] {
				root := os.join_path(base, scenario, prior_error.str(), backend)
				signature_bytes_fixture(root, scenario)!
				mut trace := &SignatureBytesTrace{ base: root }
				mut data := []u8{}
				mut length := uint(777)
				mut code := 0
				mut success := false
				if backend == 'reference' {
					handle := initialize('/', os.join_path(root, 'db'))!
					defer { handle.release() or { eprintln(err) } }
					handle.option_add_cachedir(os.join_path(root, 'cache'))!
					db := handle.register_syncdb('core', 0)!
					pkg := db.get_pkg('app') or { return error('missing C package') }
					state := C.v_alpm_reference_log_install(handle, signature_bytes_reference_log, trace)
					defer { C.v_alpm_reference_log_remove(handle, state) }
					if prior_error {
						if _ := handle.register_syncdb('', 0) {
							assert false
						}
						assert int(handle.errno()) == 6
					}
					mut buffer := &u8(unsafe { nil })
					status := C.oracle_alpm_pkg_get_sig(pkg, &buffer, &length)
					success = status == 0
					if success {
						data = unsafe { buffer.vbytes(int(length)).clone() }
						C.free(buffer)
					}
					code = int(handle.errno())
				} else if backend == 'core' {
					mut handle := engine.initialize('/', os.join_path(root, 'db'))!
					defer { handle.release() or { eprintln(err) } }
					handle.add_string_list(.cache_dirs, os.join_path(root, 'cache'))!
					mut db := handle.register_syncdb('core', 0)!
					pkg := db.get_pkg('app') or { return error('missing core package') }
					handle.set_log_callback(signature_bytes_core_log, trace)!
					if prior_error {
						if _ := handle.register_syncdb('', 0) {
							assert false
						}
						assert int(handle.errno()) == 6
					}
					if bytes := handle.package_signature_bytes(pkg, &length) {
						success = true
						data = bytes.clone()
					}
					code = int(handle.errno())
				} else {
					handle := facade.initialize('/', os.join_path(root, 'db'))!
					defer { handle.release() or { eprintln(err) } }
					handle.option_add_cachedir(os.join_path(root, 'cache'))!
					db := handle.register_syncdb('core', 0)!
					pkg := db.get_pkg('app') or { return error('missing public package') }
					handle.option_set_logcb_line(signature_bytes_public_log, trace)!
					if prior_error {
						if _ := handle.register_syncdb('', 0) {
							assert false
						}
						assert int(handle.errno()) == 6
					}
					if buffer := pkg.get_sig(&length) {
						success = true
						data = unsafe { buffer.vbytes(int(length)).clone() }
						C.free(buffer)
					}
					code = int(handle.errno())
				}
				if backend == 'reference' {
					expected_data = data.clone()
					expected_length = length
					expected_code = code
					expected_success = success
					expected_items = trace.items.clone()
				} else {
					context := '${scenario}/${prior_error}/${backend}'
					assert success == expected_success, context
					assert length == expected_length, '${context}: ${length} != ${expected_length}'
					assert data == expected_data, context
					assert code == expected_code, '${context}: ${code} != ${expected_code}'
					assert trace.items == expected_items, '${context}:\n${trace.items}\n!=\n${expected_items}'
				}
			}
		}
	}
}

fn test_signature_outputs_reject_null_lengths_and_released_native_handles() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-signature-output-guards-${os.getpid()}')
	signature_bytes_fixture(base, 'embedded-valid')!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	handle := facade.initialize('/', os.join_path(base, 'db'))!
	db := handle.register_syncdb('core', 0)!
	pkg := db.get_pkg('app') or { return error('missing public package') }
	if _ := pkg.get_sig(unsafe { nil }) {
		assert false
	}
	assert int(handle.errno()) == int(facade.Errno.wrong_args)
	mut length := uint(777)
	buffer := pkg.get_sig(&length)!
	assert length == 3
	handle.release()!
	gc_collect()
	assert unsafe { buffer.vbytes(int(length)) } == 'abc'.bytes()
	C.free(buffer)
	if _ := pkg.get_sig(&length) {
		assert false
	}
	assert int(handle.errno()) == int(facade.Errno.handle_null)
}
