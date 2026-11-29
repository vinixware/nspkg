module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import nspkg.tests.signaturefixtures
import encoding.base64
import os
import time

#include "@DIR/../reference_log.h"

type SignatureLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, SignatureLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

struct SignatureLogTrace {
	root string
mut:
	items []string
}

fn (mut trace SignatureLogTrace) log(level u32, message string) {
	if level == 4 && (message.starts_with('returning error ') || message.starts_with('got error ')) {
		return
	}
	trace.items << 'log:${level}:' + message.replace(trace.root, 'ROOT')
}

fn signature_log_reference(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &SignatureLogTrace(context) }
	trace.log(level, unsafe { cstring_to_vstring(message) })
}

fn signature_log_public(context voidptr, level facade.LogLevel, message &u8) {
	mut trace := unsafe { &SignatureLogTrace(context) }
	trace.log(u32(level), unsafe { cstring_to_vstring(message) })
}

fn signature_log_core(context voidptr, level engine.LogLevel, message string) {
	mut trace := unsafe { &SignatureLogTrace(context) }
	trace.log(u32(level), message)
}

fn signature_log_results(list &SigList) []string {
	mut out := []string{}
	for i in 0 .. int(list.count) {
		result := unsafe { list.results[i] }
		key := result.key
		out << '${int(result.status)}:${int(result.validity)}:${key.data != unsafe { nil }}:' + cstring_to_vstring_or_none(key.fingerprint) + ':' + cstring_to_vstring_or_none(key.uid) + ':${key.fingerprint != unsafe { nil }}:${key.uid != unsafe { nil }}:${key.name != unsafe { nil }}:${key.email != unsafe { nil }}'
		if key.data != unsafe { nil } {
			actual := unsafe { &C._gpgme_key(key.data) }
			assert unsafe { &u8(actual.subkeys.fpr) } == key.fingerprint
			assert unsafe { &u8(actual.uids.uid) } == key.uid
			assert unsafe { &u8(actual.uids.name) } == key.name
			assert unsafe { &u8(actual.uids.email) } == key.email
		}
	}
	return out
}

fn signature_log_native_results(results []engine.SigResult) []string {
	return results.map('${int(it.status)}:${int(it.validity)}:${it.key.known}:${it.key.fingerprint}:${it.key.uid}:${it.key.fingerprint != ''}:${it.key.known}:${it.key.known && it.key.name != ''}:${it.key.known && it.key.email != ''}')
}

fn test_signature_key_data_supports_gpgme_references_after_handle_release() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-signature-key-lifetime-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	ring := signaturefixtures.create(os.join_path(base, 'keys'))!
	defer { signaturefixtures.cleanup(ring.path) or { eprintln(err) } }
	path := os.join_path(base, 'package.pkg.tar')
	archivefixtures.write(path, [archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = app\npkgver = 1-1\n' }], false)!
	ring.sign(path, [ring.fingerprint], false)!
	handle := facade.initialize('/', base)!
	handle.option_set_gpgdir(ring.path)!
	pkg := handle.pkg_load(path, 0, 0)!
	results := pkg.check_pgp_signature() or { return error('missing public signature result') }
	assert results.count == 1
	key := unsafe { &C._gpgme_key(results.results[0].key.data) }
	assert key != unsafe { nil }
	C.gpgme_key_ref(key)
	defer { C.gpgme_key_unref(key) }
	pkg.free_pkg()!
	handle.release()!
	gc_collect()
	assert unsafe { cstring_to_vstring(results.results[0].key.fingerprint) } == ring.fingerprint
	assert unsafe { &u8(key.uids.uid) } == unsafe { results.results[0].key.uid }
	results.cleanup()!
	assert results.count == 0
	gc_collect()
	assert unsafe { cstring_to_vstring(&u8(key.subkeys.fpr)) } == ring.fingerprint
	assert unsafe { cstring_to_vstring(&u8(key.uids.uid)) } == 'Native ALPM Fixture <alpm-fixture@example.invalid>'
}

fn signature_log_path(root string, mode string) string {
	return os.join_path(root, if mode == 'database' { 'sync/core.db' } else { 'signed.pkg.tar' })
}

fn signature_log_prepare(path string, scenario string, bytes []u8, sig []u8) ! {
	os.write_file_array(path, bytes)!
	os.write_file_array(path + '.sig', sig)!
	match scenario {
		'missing-signature' { os.rm(path + '.sig')! }
		'empty-signature' { os.write_file(path + '.sig', '')! }
		'garbage-signature' { os.write_file(path + '.sig', 'not a signature')! }
		'signature-directory' {
			os.rm(path + '.sig')!
			os.mkdir(path + '.sig')!
		}
		'signature-dangling' {
			os.rm(path + '.sig')!
			os.symlink('absent', path + '.sig')!
		}
		'signature-loop' {
			os.rm(path + '.sig')!
			os.symlink(os.file_name(path) + '.sig', path + '.sig')!
		}
		'signature-unreadable' { os.chmod(path + '.sig', 0)! }
		'missing-data' { os.rm(path)! }
		'data-directory' {
			os.rm(path)!
			os.mkdir(path)!
		}
		'data-dangling' {
			os.rm(path)!
			os.symlink('absent', path)!
		}
		'data-loop' {
			os.rm(path)!
			os.symlink(os.file_name(path), path)!
		}
		'data-unreadable' { os.chmod(path, 0)! }
		'tampered' { os.write_file(path, 'tampered payload')! }
		else {}
	}
}

fn signature_log_metadata(root string, scenario string, sig []u8) ! {
	encoded := if scenario == 'embedded-invalid' {
		'????'
	} else if scenario == 'embedded-empty' {
		''
	} else {
		base64.encode(sig)
	}
	filename := if scenario == 'no-filename' { '' } else { '%FILENAME%\nsigned.pkg.tar\n\n' }
	archivefixtures.write(os.join_path(root, 'sync/metadata.db'), [archivefixtures.Entry{
		name: 'app-1-1/desc'
		text: filename + '%PGPSIG%\n${encoded}\n\n'
	}], false)!
}

fn signature_log_reference_check(mode string, db &DB, pkg &Package) ?&SigList {
	if mode == 'database' { return db.check_pgp_signature() }
	return pkg.check_pgp_signature()
}

fn signature_log_reference_run(root string, home string, mode string, scenario string, prior bool, bytes []u8, good_sig []u8, sig []u8) ![]string {
	os.mkdir_all(os.join_path(root, 'sync'))!
	path := signature_log_path(root, mode)
	signature_log_prepare(path, 'valid', bytes, good_sig)!
	handle := initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	handle.option_set_gpgdir(home)!
	warm := handle.pkg_load(path, 0, 0)!
	defer { warm.free_pkg() or { eprintln(err) } }
	warmed := warm.check_pgp_signature() or { return error('reference signature warmup failed') }
	warmed.cleanup()!
	mut pkg := warm
	mut db := unsafe { &DB(nil) }
	if mode == 'database' { db = handle.register_syncdb('core', 0)! }
	if mode == 'embedded' {
		signature_log_metadata(root, scenario, sig)!
		db = handle.register_syncdb('metadata', 0)!
		pkg = db.get_pkg('app') or { return error('missing reference sync package') }
	}
	signature_log_prepare(path, scenario, bytes, sig)!
	previous := os.getwd()
	os.chdir(root)!
	defer { os.chdir(previous) or { eprintln(err) } }
	mut trace := &SignatureLogTrace{ root: root }
	state := C.v_alpm_reference_log_install(handle, signature_log_reference, trace)
	defer { C.v_alpm_reference_log_remove(handle, state) }
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	if results := signature_log_reference_check(mode, db, pkg) {
		code := int(handle.errno())
		trace.items << 'result:${code}:${signature_log_results(results)}'
		results.cleanup()!
	} else {
		trace.items << 'error:${int(handle.errno())}'
	}
	return trace.items.clone()
}

fn signature_log_public_check(mode string, db &facade.DB, pkg &facade.Package) ?&facade.SigList {
	if mode == 'database' { return db.check_pgp_signature() }
	return pkg.check_pgp_signature()
}

fn signature_log_public_run(root string, home string, mode string, scenario string, prior bool, bytes []u8, good_sig []u8, sig []u8) ![]string {
	os.mkdir_all(os.join_path(root, 'sync'))!
	path := signature_log_path(root, mode)
	signature_log_prepare(path, 'valid', bytes, good_sig)!
	handle := facade.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	handle.option_set_gpgdir(home)!
	warm := handle.pkg_load(path, 0, 0)!
	defer { warm.free_pkg() or { eprintln(err) } }
	warmed := warm.check_pgp_signature() or { return error('public signature warmup failed') }
	warmed.cleanup()!
	mut pkg := warm
	mut db := unsafe { &facade.DB(nil) }
	if mode == 'database' { db = handle.register_syncdb('core', 0)! }
	if mode == 'embedded' {
		signature_log_metadata(root, scenario, sig)!
		db = handle.register_syncdb('metadata', 0)!
		pkg = db.get_pkg('app') or { return error('missing public sync package') }
	}
	signature_log_prepare(path, scenario, bytes, sig)!
	previous := os.getwd()
	os.chdir(root)!
	defer { os.chdir(previous) or { eprintln(err) } }
	mut trace := &SignatureLogTrace{ root: root }
	handle.option_set_logcb_line(signature_log_public, trace)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	if results := signature_log_public_check(mode, db, pkg) {
		code := int(handle.errno())
		trace.items << 'result:${code}:${signature_log_results(unsafe { &SigList(results) })}'
		results.cleanup()!
	} else {
		trace.items << 'error:${int(handle.errno())}'
	}
	return trace.items.clone()
}

fn signature_log_core_run(root string, home string, mode string, scenario string, prior bool, bytes []u8, good_sig []u8, sig []u8) ![]string {
	os.mkdir_all(os.join_path(root, 'sync'))!
	path := signature_log_path(root, mode)
	signature_log_prepare(path, 'valid', bytes, good_sig)!
	mut handle := engine.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	handle.set_string_option(.gpgdir, home)!
	handle.check_signature(path, none)!
	signature_log_prepare(path, scenario, bytes, sig)!
	previous := os.getwd()
	os.chdir(root)!
	defer { os.chdir(previous) or { eprintln(err) } }
	mut trace := &SignatureLogTrace{ root: root }
	handle.set_log_callback(signature_log_core, trace)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
	}
	name := if mode == 'embedded' { 'signed.pkg.tar' } else { path }
	embedded := if mode != 'embedded' {
		?string(none)
	} else if scenario == 'embedded-invalid' {
		?string('????')
	} else if scenario == 'embedded-empty' {
		?string('')
	} else {
		?string(base64.encode(sig))
	}
	if results := handle.check_signature(name, embedded) {
		code := int(handle.errno())
		trace.items << 'result:${code}:${signature_log_native_results(results)}'
	} else {
		trace.items << 'error:${int(handle.errno())}'
	}
	return trace.items.clone()
}

fn test_signature_check_messages_results_and_errno_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-signature-logs-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	ring := signaturefixtures.create(os.join_path(base, 'keys'))!
	defer { signaturefixtures.cleanup(ring.path) or { eprintln(err) } }
	bytes := archivefixtures.tar_bytes([archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = app\npkgver = 1-1\n' }])
	signed := os.join_path(base, 'seed.pkg.tar')
	os.write_file_array(signed, bytes)!
	ring.sign(signed, [ring.fingerprint], false)!
	good_sig := os.read_bytes(signed + '.sig')!
	ring.sign(signed, [ring.fingerprint], true)!
	armored := os.read_bytes(signed + '.sig')!
	second := ring.generate('Second Log Fixture <second-log@example.invalid>')!
	ring.sign(signed, [ring.fingerprint, second], false)!
	multiple := os.read_bytes(signed + '.sig')!
	past := time.now().unix() - 172800
	expired_key := ring.generate_at('Expired Log Key <expired-log@example.invalid>', past, '1d')!
	ring.sign_at(signed, expired_key, past + 3600, '0')!
	expired_key_sig := os.read_bytes(signed + '.sig')!
	lasting := ring.generate_at('Expired Log Signature <expired-sig-log@example.invalid>', past, '0')!
	ring.sign_at(signed, lasting, past + 3600, '1d')!
	expired_sig := os.read_bytes(signed + '.sig')!
	ring.sign_at(signed, ring.fingerprint, time.now().unix() + 86400, '0')!
	future_sig := os.read_bytes(signed + '.sig')!
	unknown := signaturefixtures.create(os.join_path(base, 'unknown-keys'))!
	defer { signaturefixtures.cleanup(unknown.path) or { eprintln(err) } }
	unknown.sign(signed, [unknown.fingerprint], false)!
	unknown_sig := os.read_bytes(signed + '.sig')!
	mut mismatches := []string{}
	for scenario in ['valid', 'armored', 'missing-signature', 'empty-signature', 'garbage-signature',
		'signature-directory', 'signature-dangling', 'signature-loop', 'signature-unreadable',
		'missing-data', 'data-directory', 'data-dangling', 'data-loop', 'data-unreadable', 'tampered',
		'embedded-invalid', 'embedded-empty', 'no-filename', 'multiple', 'unknown-key', 'disabled',
		'trust-undefined', 'trust-never', 'trust-marginal', 'trust-full', 'expired-key',
		'expired-signature', 'future-signature'] {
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
		for mode in ['package', 'database', 'embedded'] {
			if scenario in ['embedded-invalid', 'embedded-empty', 'no-filename'] && mode != 'embedded' {
				continue
			}
			for prior in [false, true] {
				mut expected := []string{}
				for backend in ['reference', 'core', 'public'] {
					if scenario == 'no-filename' && backend == 'core' { continue }
					root := os.join_path(base, scenario, mode, prior.str(), backend)
					sig := match scenario {
						'armored' { armored.clone() }
						'multiple' { multiple.clone() }
						'unknown-key' { unknown_sig.clone() }
						'expired-key' { expired_key_sig.clone() }
						'expired-signature' { expired_sig.clone() }
						'future-signature' { future_sig.clone() }
						else { good_sig.clone() }
					}
					result := match backend {
						'reference' {
							signature_log_reference_run(root, ring.path, mode, scenario, prior, bytes, good_sig, sig)!
						}
						'core' {
							signature_log_core_run(root, ring.path, mode, scenario, prior, bytes, good_sig, sig)!
						}
						else {
							signature_log_public_run(root, ring.path, mode, scenario, prior, bytes, good_sig, sig)!
						}
					}
					if backend == 'reference' {
						expected = result.clone()
					} else if result != expected {
						mismatches << '${scenario}/${mode}/${prior}/${backend}:\n${result}\n!=\n${expected}'
					}
				}
			}
		}
	}
	assert mismatches.len == 0, mismatches.join('\n')
}
