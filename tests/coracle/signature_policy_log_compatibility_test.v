module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import nspkg.tests.signaturefixtures
import os
import time

#include "@DIR/../reference_log.h"

type PolicyLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, PolicyLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)
fn C.stat(&char, &C.stat) i32

struct PolicyLogTrace {
	root string
mut:
	items []string
}

fn (mut trace PolicyLogTrace) log(level u32, message string) {
	if level == 4 && (message.starts_with('returning error ') || message.starts_with('got error ')) {
		return
	}
	trace.items << 'log:${level}:' + message.replace(trace.root, 'ROOT')
}

fn policy_reference_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &PolicyLogTrace(context) }
	trace.log(level, unsafe { cstring_to_vstring(message) })
}

fn policy_public_log(context voidptr, level facade.LogLevel, message &u8) {
	mut trace := unsafe { &PolicyLogTrace(context) }
	trace.log(u32(level), unsafe { cstring_to_vstring(message) })
}

fn policy_core_log(context voidptr, level engine.LogLevel, message string) {
	mut trace := unsafe { &PolicyLogTrace(context) }
	trace.log(u32(level), message)
}

fn policy_decline(context voidptr, uid string, fingerprint string) bool {
	mut trace := unsafe { &PolicyLogTrace(context) }
	trace.items << 'question:${uid}:${fingerprint}'
	return false
}

fn policy_reference_question(context voidptr, value &Question) {
	if unsafe { value.type_ } != .import_key {
		assert false
	}
	mut question := unsafe { &QuestionImportKey(value) }
	question.import_ = i32(policy_decline(context, cstring_to_vstring_or_none(question.uid), cstring_to_vstring_or_none(question.fingerprint)))
}

fn policy_public_question(context voidptr, value &facade.Question) {
	policy_reference_question(context, unsafe { &Question(value) })
}

fn policy_path(root string, mode string) string {
	return os.join_path(root, if mode == 'database' { 'sync/core.db' } else { 'package.pkg.tar' })
}

fn policy_fixture(path string, scenario string, bytes []u8, sig []u8) ! {
	os.write_file_array(path, bytes)!
	os.write_file_array(path + '.sig', sig)!
	match scenario {
		'missing' { os.rm(path + '.sig')! }
		'empty' { os.write_file(path + '.sig', '')! }
		'garbage' { os.write_file(path + '.sig', 'not a signature')! }
		'tampered' { os.write_file(path, 'tampered payload')! }
		else {}
	}
}

fn policy_reference(root string, home string, mode string, scenario string, level int, prior bool, bytes []u8, warm_sig []u8, sig []u8) ![]string {
	os.mkdir_all(os.join_path(root, 'sync'))!
	path := policy_path(root, mode)
	policy_fixture(path, 'valid', bytes, warm_sig)!
	handle := initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	handle.option_set_gpgdir(home)!
	warm := handle.pkg_load(path, 0, 0)!
	defer { warm.free_pkg() or { eprintln(err) } }
	warmed := warm.check_pgp_signature() or { return error('reference warmup failed') }
	warmed.cleanup()!
	policy_fixture(path, scenario, bytes, sig)!
	mut trace := &PolicyLogTrace{ root: root }
	handle.option_set_questioncb(policy_reference_question, trace)!
	state := C.v_alpm_reference_log_install(handle, policy_reference_log, trace)
	defer { C.v_alpm_reference_log_remove(handle, state) }
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	if mode == 'package' {
		if pkg := handle.pkg_load(path, 1, level) {
			trace.items << 'result:${int(handle.errno())}:${pkg.get_name()}:${int(pkg.get_validation())}'
			pkg.free_pkg()!
		} else {
			trace.items << 'error:${int(handle.errno())}'
		}
	} else {
		db := handle.register_syncdb('core', level << 10)!
		trace.items << 'registered:${int(handle.errno())}'
		if valid := db.get_valid() {
			trace.items << 'valid:${valid}:${int(handle.errno())}'
		} else {
			trace.items << 'invalid:${int(handle.errno())}'
		}
	}
	return trace.items.clone()
}

fn policy_public(root string, home string, mode string, scenario string, level int, prior bool, bytes []u8, warm_sig []u8, sig []u8) ![]string {
	os.mkdir_all(os.join_path(root, 'sync'))!
	path := policy_path(root, mode)
	policy_fixture(path, 'valid', bytes, warm_sig)!
	handle := facade.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	handle.option_set_gpgdir(home)!
	warm := handle.pkg_load(path, 0, 0)!
	defer { warm.free_pkg() or { eprintln(err) } }
	warmed := warm.check_pgp_signature() or { return error('public warmup failed') }
	warmed.cleanup()!
	policy_fixture(path, scenario, bytes, sig)!
	mut trace := &PolicyLogTrace{ root: root }
	handle.option_set_questioncb(policy_public_question, trace)!
	handle.option_set_logcb_line(policy_public_log, trace)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	if mode == 'package' {
		if pkg := handle.pkg_load(path, 1, level) {
			trace.items << 'result:${int(handle.errno())}:${pkg.get_name()}:${int(pkg.get_validation())}'
			pkg.free_pkg()!
		} else {
			trace.items << 'error:${int(handle.errno())}'
		}
	} else {
		db := handle.register_syncdb('core', level << 10)!
		trace.items << 'registered:${int(handle.errno())}'
		if valid := db.get_valid() {
			trace.items << 'valid:${valid}:${int(handle.errno())}'
		} else {
			trace.items << 'invalid:${int(handle.errno())}'
		}
	}
	return trace.items.clone()
}

fn policy_core(root string, home string, mode string, scenario string, level int, prior bool, bytes []u8, warm_sig []u8, sig []u8) ![]string {
	os.mkdir_all(os.join_path(root, 'sync'))!
	path := policy_path(root, mode)
	policy_fixture(path, 'valid', bytes, warm_sig)!
	mut handle := engine.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	handle.set_string_option(.gpgdir, home)!
	handle.check_signature(path, none)!
	policy_fixture(path, scenario, bytes, sig)!
	mut trace := &PolicyLogTrace{ root: root }
	handle.set_signature_questions(engine.SignatureQuestions{ context: trace, import_key: policy_decline })!
	handle.set_log_callback(policy_core_log, trace)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	if mode == 'package' {
		if pkg := handle.load_package(path, true, u32(level)) {
			trace.items << 'result:${int(handle.errno())}:${pkg.name}:${int(pkg.validation)}'
		} else {
			trace.items << 'error:${int(handle.errno())}'
		}
	} else {
		mut db := handle.register_syncdb('core', u32(level << 10))!
		trace.items << 'registered:${int(handle.errno())}'
		if valid := db.get_valid() {
			trace.items << 'valid:${valid}:${int(handle.errno())}'
		} else {
			trace.items << 'invalid:${int(handle.errno())}'
		}
	}
	return trace.items.clone()
}

fn test_signature_validation_policy_logs_questions_and_errors_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-signature-policy-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	ring := signaturefixtures.create(os.join_path(base, 'keys'))!
	defer { signaturefixtures.cleanup(ring.path) or { eprintln(err) } }
	bytes := archivefixtures.tar_bytes([archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = app\npkgver = 1-1\n' }])
	signed := os.join_path(base, 'seed.pkg.tar')
	os.write_file_array(signed, bytes)!
	ring.sign(signed, [ring.fingerprint], false)!
	good := os.read_bytes(signed + '.sig')!
	ring.sign(signed, [ring.fingerprint], true)!
	armored := os.read_bytes(signed + '.sig')!
	past := time.now().unix() - 172800
	expired_key := ring.generate_at('Expired Policy Key <expired-policy@example.invalid>', past, '1d')!
	ring.sign_at(signed, expired_key, past + 3600, '0')!
	expired_key_sig := os.read_bytes(signed + '.sig')!
	lasting := ring.generate_at('Expired Policy Signature <expired-policy-sig@example.invalid>', past, '0')!
	ring.sign_at(signed, lasting, past + 3600, '1d')!
	expired_sig := os.read_bytes(signed + '.sig')!
	ring.gpg(['--output', os.join_path(ring.path, 'pubring.gpg'), '--export'])!
	unknown := signaturefixtures.create(os.join_path(base, 'unknown-keys'))!
	defer { signaturefixtures.cleanup(unknown.path) or { eprintln(err) } }
	unknown.sign(signed, [unknown.fingerprint], false)!
	unknown_sig := os.read_bytes(signed + '.sig')!
	prefix := 'pkgname = app\npkgver = 1-1\npkgdesc = '
	mut info := C.stat{}
	assert C.stat(unsafe { &char(signed.str) }, &info) == 0
	block_size := if info.st_blksize > u64(C.BUFSIZ) { int(info.st_blksize) } else { int(C.BUFSIZ) }
	block_bytes := archivefixtures.tar_bytes([archivefixtures.Entry{ name: '.PKGINFO', text: prefix + 'x'.repeat(block_size - 512 - 10 - prefix.len) + '\x00pkgname = changed\n' }])
	os.write_file_array(signed, block_bytes)!
	ring.sign(signed, [ring.fingerprint], false)!
	block_sig := os.read_bytes(signed + '.sig')!
	mut mismatches := []string{}
	for scenario in ['valid', 'missing', 'empty', 'garbage', 'armored', 'tampered', 'disabled',
		'unknown-key', 'trust-undefined', 'trust-never', 'trust-marginal', 'trust-full', 'key-expired',
		'sig-expired', 'block-nul'] {
		trust := match scenario {
			'trust-undefined' { 2 }
			'trust-never' { 3 }
			'trust-marginal' { 4 }
			'trust-full' { 5 }
			else { 6 }
		}
		ring.trust(ring.fingerprint, trust)!
		ring.gpg(['--yes', '--edit-key', ring.fingerprint,
			if scenario == 'disabled' { 'disable' } else { 'enable' }, 'save'])!
		sig := match scenario {
			'armored' { armored.clone() }
			'unknown-key' { unknown_sig.clone() }
			'key-expired' { expired_key_sig.clone() }
			'sig-expired' { expired_sig.clone() }
			'block-nul' { block_sig.clone() }
			else { good.clone() }
		}
		data := if scenario == 'block-nul' { block_bytes.clone() } else { bytes.clone() }
		for level in [0, 1, 3, 5, 7, 9, 11, 13, 15] {
			for mode in ['package', 'database'] {
				for prior in [false, true] {
					mut expected := []string{}
					for backend in ['reference', 'core', 'public'] {
						root := os.join_path(base, scenario, level.str(), mode, prior.str(), backend)
						result := match backend {
							'reference' {
								policy_reference(root, ring.path, mode, scenario, level, prior, data, good, sig)!
							}
							'core' {
								policy_core(root, ring.path, mode, scenario, level, prior, data, good, sig)!
							}
							else {
								policy_public(root, ring.path, mode, scenario, level, prior, data, good, sig)!
							}
						}
						if backend == 'reference' {
							if scenario == 'block-nul' && mode == 'package' {
								assert result.last().contains(':changed:'), result.str()
							}
							expected = result.clone()
						} else {
							mut wanted := expected.clone()
							if mode == 'package' && level != 0 && scenario in ['empty', 'unknown-key',
								'key-expired'] {
								// keep a meaningful error when the source returns failure with errno OK.
								assert expected.last() == 'error:0', '${scenario}: ${expected}'
								wanted[wanted.len - 1] = 'error:37'
							}
							if result != wanted {
								mismatches << '${scenario}/${level}/${mode}/${prior}/${backend}:\n${result}\n!=\n${wanted}'
							}
						}
					}
				}
			}
		}
	}
	assert mismatches.len == 0, mismatches.join('\n')
}
