module coracle

import nspkg as facade
import nspkg.engine
import os

#include "@DIR/../reference_log.h"

type LocalMetadataLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, LocalMetadataLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

struct LocalMetadataTrace {
	base string
mut:
	items      []string
	close_desc bool
	did_close  bool
}

fn (mut trace LocalMetadataTrace) log(level u32, message string) {
	if trace.close_desc && level == 2 && message.contains("unknown key '%FAULT%'") {
		target := os.join_path(trace.base, 'local', 'app-1-1', 'desc')
		for name in os.ls('/proc/self/fd') or {
			assert false, err.msg()
			[]string{}
		} {
			actual := os.readlink('/proc/self/fd/' + name) or { continue }
			if actual == target {
				assert C.close(i32(name.int())) == 0
				trace.did_close = true
				trace.close_desc = false
				break
			}
		}
		assert trace.did_close
	}
	if level !in [u32(1), 2, 8] { return }
	if level == 8 && !message.starts_with('loading package data for ') { return }
	trace.items << 'log:${level}:' + message.replace(trace.base, 'BASE')
}

fn local_metadata_reference_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &LocalMetadataTrace(context) }
	trace.log(level, unsafe { cstring_to_vstring(message) })
}

fn local_metadata_public_log(context voidptr, level facade.LogLevel, message &u8) {
	mut trace := unsafe { &LocalMetadataTrace(context) }
	trace.log(u32(level), unsafe { cstring_to_vstring(message) })
}

fn local_metadata_fixture(root string, scenario string) ! {
	entry := os.join_path(root, 'local', 'app-1-1')
	os.mkdir_all(entry)!
	os.write_file(os.join_path(root, 'local', 'ALPM_DB_VERSION'), '9\n')!
	mut desc := '%NAME%\napp\n\n%VERSION%\n1-1\n\n%DESC%\nkept\n\n%REASON%\n1\n\n'
	mut files := '%FILES%\nusr/bin/app\netc/app\n\n%BACKUP%\netc/app\tabc\n\n'
	match scenario {
		'unknown-key' { desc += '%FUTURE%\na\nb\n\n' }
		'unknown-line' { desc += 'future line\na\nb\n\n' }
		'name-mismatch' { desc += '%NAME%\nother\n\n' }
		'version-mismatch' { desc += '%VERSION%\n2-1\n\n' }
		'unknown-reason' { desc += '%REASON%\nfuture\n\n' }
		'unknown-validation' { desc += '%VALIDATION%\nnone\nsha256\nfuture\npgp\n\n' }
		'ordered-diagnostics' {
			desc += '%NAME%\nother\n\n%FUTURE%\na\n\n%REASON%\nfuture\n\n%VALIDATION%\nwhat\n\n%VERSION%\n2-1\n\n'
		}
		'bad-xdata' { desc += '%XDATA%\na=b\ninvalid\nc=d\n\n' }
		'empty-xdata-name' { desc += '%XDATA%\n=value\n\n' }
		'empty-xdata-value' { desc += '%XDATA%\nname=\n\n' }
		'duplicate-desc' { desc += '%DESC%\nlast\n\n' }
		'duplicate-lists' {
			desc += '%GROUPS%\na\n\n%GROUPS%\nb\n\n%LICENSE%\nx\n\n%LICENSE%\ny\n\n'
		}
		'scalar-eof' { desc = '%DESC%\nvalue' }
		'scalar-newline-eof' { desc = '%DESC%\nvalue\n' }
		'header-eof' { desc = '%DESC%' }
		'header-newline-eof' { desc = '%DESC%\n' }
		'list-eof' { desc = '%GROUPS%\na\nb' }
		'list-newline-eof' { desc = '%GROUPS%\na\nb\n' }
		'empty-desc' { desc = '' }
		'crlf' { desc = '%DESC%\r\nvalue\r\n\r\n%REASON%\n1\r\n\n' }
		'nul-value' { desc += '%DESC%\na\x00b\n\n' }
		'long-1022', 'long-1023', 'long-1024', 'long-2046' {
			desc = '%DESC%\n' + 'x'.repeat(scenario.all_after('long-').int()) + '\n\n'
		}
		'long-no-newline' { desc = '%DESC%\n' + 'x'.repeat(1023) }
		'long-key' { desc += '%'.repeat(1100) + '\nignored\n\n' }
		'files-long' { files = '%FILES%\n' + 'x'.repeat(1100) + '\n\n' }
		'files-empty' { files = '' }
		'files-eof' { files = '%FILES%\na\nb' }
		'files-unknown' { files = '%FUTURE%\na\n%FILES%\nb\n\n' }
		'files-duplicates' { files += '%FILES%\nlast\n\n%BACKUP%\nother\tdef\n\n' }
		'read-error-scalar' { desc += '%FAULT%\nignored\n\n%DESC%\n' + 'x'.repeat(6000) + '\n\n' }
		'read-error-groups', 'read-error-licenses', 'read-error-depends',
		'read-error-validation', 'read-error-xdata' {
			key := scenario.all_after('read-error-').to_upper()
			desc += '%FAULT%\nignored\n\n%${key}%\n'
			for index in 0 .. 70 {
				desc += if key == 'XDATA' { 'key${index}=value' } else { 'value${index}' }
				desc += 'x'.repeat(90) + '\n'
			}
			desc += '\n'
		}
		else {}
	}
	if scenario == 'desc-directory' {
		os.mkdir(os.join_path(entry, 'desc'))!
	} else if scenario == 'desc-dangling' {
		os.symlink('absent', os.join_path(entry, 'desc'))!
	} else if scenario != 'desc-missing' {
		os.write_file(os.join_path(entry, 'desc'), desc)!
		if scenario == 'desc-unreadable' { os.chmod(os.join_path(entry, 'desc'), 0)! }
	}
	if scenario == 'files-dangling' {
		os.symlink('absent', os.join_path(entry, 'files'))!
	} else if scenario != 'files-missing' {
		os.write_file(os.join_path(entry, 'files'), files)!
		if scenario == 'files-unreadable' { os.chmod(os.join_path(entry, 'files'), 0)! }
	}
	os.write_file(os.join_path(entry, 'install'), 'scriptlet')!
}

fn (mut trace LocalMetadataTrace) result(name string, value string, code int) {
	trace.items << 'result:${name}:${value}:${code}'
}

fn local_metadata_reference_query(mut trace LocalMetadataTrace, pkg &Package, handle &Handle, operation string) {
	trace.items << 'call:' + operation
	match operation {
		'desc' {
			value := pkg.get_desc()
			trace.result(operation, value, int(handle.errno()))
		}
		'reason' {
			value := int(pkg.get_reason()).str()
			trace.result(operation, value, int(handle.errno()))
		}
		'groups' {
			value := pkg.get_groups().strs().join('|')
			trace.result(operation, value, int(handle.errno()))
		}
		'licenses' {
			value := pkg.get_licenses().strs().join('|')
			trace.result(operation, value, int(handle.errno()))
		}
		'depends' {
			value := pkg.get_depends().depends().map(it.compute_string()).join('|')
			trace.result(operation, value, int(handle.errno()))
		}
		'validation' {
			value := int(pkg.get_validation()).str()
			trace.result(operation, value, int(handle.errno()))
		}
		'files' {
			value := pkg.get_files().names().join('|')
			trace.result(operation, value, int(handle.errno()))
		}
		'xdata' {
			mut values := []string{}
			mut cursor := pkg.get_xdata()
			for cursor != unsafe { nil } {
				item := unsafe { &PkgXdata(cursor.data) }
				values << cstring_to_vstring_or_none(item.name) + '=' + cstring_to_vstring_or_none(item.value)
				cursor = cursor.next
			}
			trace.result(operation, values.join('|'), int(handle.errno()))
		}
		'scriptlet' {
			value := pkg.has_scriptlet().str()
			trace.result(operation, value, int(handle.errno()))
		}
		else {
			assert false
		}
	}
}

fn local_metadata_public_query(mut trace LocalMetadataTrace, pkg &facade.Package, handle &facade.Handle, operation string) {
	trace.items << 'call:' + operation
	match operation {
		'desc' {
			value := pkg.get_desc()
			trace.result(operation, value, int(handle.errno()))
		}
		'reason' {
			value := int(pkg.get_reason()).str()
			trace.result(operation, value, int(handle.errno()))
		}
		'groups' {
			value := pkg.get_groups().strs().join('|')
			trace.result(operation, value, int(handle.errno()))
		}
		'licenses' {
			value := pkg.get_licenses().strs().join('|')
			trace.result(operation, value, int(handle.errno()))
		}
		'depends' {
			value := pkg.get_depends().depends().map(it.compute_string()).join('|')
			trace.result(operation, value, int(handle.errno()))
		}
		'validation' {
			value := int(pkg.get_validation()).str()
			trace.result(operation, value, int(handle.errno()))
		}
		'files' {
			value := pkg.get_files().names().join('|')
			trace.result(operation, value, int(handle.errno()))
		}
		'xdata' {
			mut values := []string{}
			mut cursor := pkg.get_xdata()
			for cursor != unsafe { nil } {
				item := unsafe { &PkgXdata(cursor.data) }
				values << cstring_to_vstring_or_none(item.name) + '=' + cstring_to_vstring_or_none(item.value)
				cursor = cursor.next
			}
			trace.result(operation, values.join('|'), int(handle.errno()))
		}
		'scriptlet' {
			value := pkg.has_scriptlet().str()
			trace.result(operation, value, int(handle.errno()))
		}
		else {
			assert false
		}
	}
}

fn test_local_metadata_diagnostics_partial_fields_and_fragment_reads_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-local-metadata-logs-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	scenarios := ['valid', 'unknown-key', 'unknown-line', 'name-mismatch', 'version-mismatch',
		'unknown-reason', 'unknown-validation', 'ordered-diagnostics', 'bad-xdata', 'empty-xdata-name',
		'empty-xdata-value', 'duplicate-desc', 'duplicate-lists', 'scalar-eof', 'scalar-newline-eof',
		'header-eof', 'header-newline-eof', 'list-eof', 'list-newline-eof', 'empty-desc', 'crlf',
		'nul-value', 'long-1022', 'long-1023', 'long-1024', 'long-2046', 'long-no-newline', 'long-key',
		'files-long', 'files-empty', 'files-eof', 'files-unknown', 'files-duplicates', 'desc-missing',
		'desc-directory', 'desc-unreadable', 'desc-dangling', 'files-missing', 'files-unreadable',
		'files-dangling', 'read-error-scalar', 'read-error-groups', 'read-error-licenses',
		'read-error-depends', 'read-error-validation', 'read-error-xdata']
	for scenario in scenarios {
		for first in ['desc', 'files', 'scriptlet'] {
			for prior in [false, true] {
				mut expected := []string{}
				for backend in ['reference', 'public'] {
					root := os.join_path(base, scenario, first, prior.str(), backend)
					local_metadata_fixture(root, scenario)!
					mut trace := &LocalMetadataTrace{ base: root, close_desc: scenario.starts_with('read-error-') }
					operations := [first, 'desc', 'reason', 'groups', 'licenses', 'depends',
						'validation', 'xdata', 'files', 'scriptlet', 'desc', 'files']
					if backend == 'reference' {
						handle := initialize('/', root)!
						defer { handle.release() or { eprintln(err) } }
						db := handle.get_localdb()!
						pkg := db.get_pkg('app') or { return error('missing C package') }
						state := C.v_alpm_reference_log_install(handle, local_metadata_reference_log, trace)
						defer { C.v_alpm_reference_log_remove(handle, state) }
						if prior {
							if _ := handle.register_syncdb('', 0) {
								assert false
							}
						}
						for operation in operations {
							local_metadata_reference_query(mut trace, pkg, handle, operation)
						}
						assert !scenario.starts_with('read-error-') || trace.did_close
						expected = trace.items.clone()
					} else {
						handle := facade.initialize('/', root)!
						defer { handle.release() or { eprintln(err) } }
						db := handle.get_localdb()!
						pkg := db.get_pkg('app') or { return error('missing native package') }
						handle.option_set_logcb_line(local_metadata_public_log, trace)!
						if prior {
							if _ := handle.register_syncdb('', 0) {
								assert false
							}
						}
						for operation in operations {
							local_metadata_public_query(mut trace, pkg, handle, operation)
						}
						assert !scenario.starts_with('read-error-') || trace.did_close
						assert trace.items == expected, '${scenario}/${first}/${prior}:\n${trace.items}\n!=\n${expected}'
					}
				}
			}
		}
	}
}

fn test_metadata_failure_stays_strict_for_native_transaction_commit() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-local-metadata-strict-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for scenario in ['desc-missing', 'bad-xdata', 'desc-directory', 'files-directory'] {
		path := os.join_path(base, scenario)
		local_metadata_fixture(path, scenario)!
		if scenario == 'files-directory' {
			os.rm(os.join_path(path, 'local/app-1-1/files'))!
			os.mkdir(os.join_path(path, 'local/app-1-1/files'))!
		}
		root := os.join_path(path, 'rootfs')
		os.mkdir_all(os.join_path(root, 'usr/bin'))!
		os.write_file(os.join_path(root, 'usr/bin/app'), 'keep')!
		mut handle := engine.initialize(root, path)!
		defer { handle.release() or { eprintln(err) } }
		mut db := handle.local_database()!
		pkg := db.get_pkg('app') or { return error('missing strict native package') }
		handle.start_transaction(.no_deps | .no_hooks | .no_scriptlet)!
		defer { handle.release_transaction() or { eprintln(err) } }
		handle.remove_package(pkg)!
		assert handle.prepare_transaction()!.success
		if _ := handle.commit_transaction() {
			assert false, scenario
		}
		assert handle.errno() == .db_invalid, scenario
		assert os.read_file(os.join_path(root, 'usr/bin/app'))! == 'keep'
		assert os.is_dir(os.join_path(path, 'local/app-1-1'))
	}
}
