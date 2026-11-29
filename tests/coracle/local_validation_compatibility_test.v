module coracle

import nspkg as facade
import nspkg.engine
import crypto.sha256
import os

#include <sys/resource.h>

struct C.rlimit {
mut:
	rlim_cur u64
	rlim_max u64
}

fn C.getrlimit(i32, &C.rlimit) i32
fn C.setrlimit(i32, &C.rlimit) i32

struct LocalValidationOutcome {
	success      bool
	code         int
	local_kind   u32
	local_mode   u32
	version_kind u32
	version_mode u32
	version_data string
	entries      []string
}

fn local_validation_fixture(root string, scenario string, text string) ! {
	os.mkdir_all(root)!
	if scenario == 'missing' { return }
	if scenario == 'local-file' {
		os.write_file(os.join_path(root, 'local'), 'keep this file')!
		return
	}
	if scenario == 'local-dangling' {
		os.symlink('absent', os.join_path(root, 'local'))!
		return
	}
	if scenario == 'local-symlink' {
		os.mkdir(os.join_path(root, 'elsewhere'))!
		os.symlink('elsewhere', os.join_path(root, 'local'))!
	} else {
		os.mkdir(os.join_path(root, 'local'))!
	}
	path := os.join_path(root, 'local/ALPM_DB_VERSION')
	match scenario {
		'text', 'version-unreadable', 'local-unreadable' {
			os.write_file(path, text)!
			if scenario == 'version-unreadable' { os.chmod(path, 0)! }
			if scenario == 'local-unreadable' { os.chmod(os.join_path(root, 'local'), 0)! }
		}
		'nonempty' { os.mkdir(os.join_path(root, 'local/app-1-1'))! }
		'version-directory' { os.mkdir(path)! }
		'version-dangling' { os.symlink('absent', path)! }
		'readonly-empty' { os.chmod(os.join_path(root, 'local'), 0o555)! }
		else {}
	}
}

fn local_validation_snapshot(root string, success bool, code int) !LocalValidationOutcome {
	local := os.join_path(root, 'local')
	mut local_kind := u32(0)
	mut local_mode := u32(0)
	if info := os.lstat(local) { local_kind = info.mode & 0o170000 }
	if info := os.stat(local) {
		local_mode = info.mode & 0o777
		if info.mode & 0o170000 == 0o040000 { os.chmod(local, 0o755)! }
	}
	path := os.join_path(local, 'ALPM_DB_VERSION')
	mut version_kind := u32(0)
	mut version_mode := u32(0)
	mut version_data := '<absent>'
	if info := os.lstat(path) {
		version_kind = info.mode & 0o170000
		version_mode = info.mode & 0o777
		if version_kind == 0o100000 {
			version_data = if data := os.read_bytes(path) {
				sha256.sum(data).hex()
			} else {
				'<unreadable>'
			}
		} else if version_kind == 0o120000 {
			version_data = os.readlink(path)!
		} else {
			version_data = '<not-file>'
		}
	}
	mut entries := if os.is_dir(local) { os.ls(local)! } else { []string{} }
	entries.sort()
	return LocalValidationOutcome{
		success:      success
		code:         code
		local_kind:   local_kind
		local_mode:   local_mode
		version_kind: version_kind
		version_mode: version_mode
		version_data: version_data
		entries:      entries
	}
}

fn local_validation_reference(root string, mask u32) !LocalValidationOutcome {
	prior_mask := C.umask(mask)
	defer { C.umask(prior_mask) }
	mut success := false
	mut code := 0
	if handle := initialize('/', root) {
		success = true
		handle.release()!
	} else {
		code = err.code()
	}
	return local_validation_snapshot(root, success, code)!
}

fn local_validation_core(root string, mask u32) !LocalValidationOutcome {
	prior_mask := C.umask(mask)
	defer { C.umask(prior_mask) }
	mut success := false
	mut code := 0
	if handle := engine.initialize('/', root) {
		success = true
		handle.release()!
	} else {
		code = err.code()
	}
	return local_validation_snapshot(root, success, code)!
}

fn local_validation_public(root string, mask u32) !LocalValidationOutcome {
	prior_mask := C.umask(mask)
	defer { C.umask(prior_mask) }
	mut success := false
	mut code := 0
	if handle := facade.initialize('/', root) {
		success = true
		handle.release()!
	} else {
		code = err.code()
	}
	return local_validation_snapshot(root, success, code)!
}

fn test_local_validation_version_scan_creation_errors_and_modes_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-local-validation-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	texts := ['9', '9\n', '09', '0009', '  +9 trailing', '9.0', '9e9', '0x9', '-9', '-0', '+',
		'-', '+ 9', '', '\n', ' ', '8', '10', 'invalid', '\v\f\r\t+09\n', '9\x00tail', '\x009',
		'9\xff', '\u00a09', '18446744073709551615', '18446744073709551616', '18446744073709551625',
		'-18446744073709551607', '-18446744073709551616', '-00018446744073709551607',
		'0'.repeat(10000) + '9', '-' + '9'.repeat(10000), '9 trailing ignored']
	mut mismatches := []string{}
	mut index := 0
	for scenario in ['text', 'missing', 'empty', 'nonempty', 'local-file', 'local-dangling',
		'local-symlink', 'version-directory', 'version-dangling', 'version-unreadable',
		'local-unreadable', 'readonly-empty'] {
		values := if scenario == 'text' { texts.clone() } else { ['9\n'] }
		masks := if scenario in ['missing', 'empty'] {
			[u32(0o022), 0o077, 0o111, 0o222, 0o444, 0o777]
		} else {
			[u32(0o022)]
		}
		for text in values {
			for mask in masks {
				mut expected := LocalValidationOutcome{}
				for backend in ['reference', 'core', 'public'] {
					root := os.join_path(base, index.str(), backend)
					local_validation_fixture(root, scenario, text)!
					result := match backend {
						'reference' { local_validation_reference(root, mask)! }
						'core' { local_validation_core(root, mask)! }
						else { local_validation_public(root, mask)! }
					}
					if backend == 'reference' {
						expected = result
					} else if scenario == 'missing' && mask in [u32(0o111), 0o222, 0o777] {
						// source leaves errno OK when creation succeeds but version writing fails.
						assert !expected.success
						assert !result.success && result.code == int(Errno.db_create)
						assert result == LocalValidationOutcome{ ...expected, code: int(Errno.db_create) }
					} else if result != expected {
						mismatches << '${index}/${scenario}/${mask:o}/${backend}: ${result} != ${expected}'
					}
				}
				index++
			}
		}
	}
	assert mismatches.len == 0, mismatches.join('\n')
}

fn local_validation_ignore_size_signal(_ os.Signal) {}

fn local_validation_limited_write(root string, backend string) !LocalValidationOutcome {
	mut saved := C.rlimit{}
	assert C.getrlimit(C.RLIMIT_FSIZE, &saved) == 0
	prior := os.signal_opt(.xfsz, local_validation_ignore_size_signal)!
	defer { os.signal_opt(.xfsz, prior) or { assert false, err.msg() } }
	limited := C.rlimit{ rlim_cur: 0, rlim_max: saved.rlim_max }
	assert C.setrlimit(C.RLIMIT_FSIZE, &limited) == 0
	defer { assert C.setrlimit(C.RLIMIT_FSIZE, &saved) == 0 }
	return match backend {
		'reference' { local_validation_reference(root, 0o022)! }
		'core' { local_validation_core(root, 0o022)! }
		else { local_validation_public(root, 0o022)! }
	}
}

fn test_local_version_write_failure_is_rejected_instead_of_being_reported_as_valid() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-local-version-write-fault-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for scenario in ['missing', 'empty'] {
		mut expected := LocalValidationOutcome{}
		for backend in ['reference', 'core', 'public'] {
			root := os.join_path(base, scenario, backend)
			local_validation_fixture(root, scenario, '')!
			result := local_validation_limited_write(root, backend)!
			if backend == 'reference' {
				assert result.success && result.code == 0
				assert result.version_data == sha256.sum([]u8{}).hex()
				expected = result
			} else {
				code := if scenario == 'missing' {
					int(Errno.db_create)
				} else {
					int(Errno.db_version)
				}
				assert result == LocalValidationOutcome{ ...expected, success: false, code: code }, '${scenario}/${backend}: ${result}'
			}
		}
	}
}
