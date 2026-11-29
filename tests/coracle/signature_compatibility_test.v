module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import nspkg.tests.signaturefixtures
import encoding.base64
import os
import time

fn c_signature_results(list &SigList) []string {
	mut output := []string{}
	for index in 0 .. int(list.count) {
		result := unsafe { list.results[index] }
		key := result.key
		output << '${int(result.status)}|${int(result.validity)}|${key.data != unsafe { nil }}|${cstring_to_vstring_or_none(key.fingerprint)}|${cstring_to_vstring_or_none(key.uid)}|${cstring_to_vstring_or_none(key.name)}|${cstring_to_vstring_or_none(key.email)}|${key.created}|${key.expires}|${key.length}|${key.revoked}'
	}
	return output
}

fn native_signature_results(results []engine.SigResult) []string {
	return results.map('${int(it.status)}|${int(it.validity)}|${it.key.known}|${it.key.fingerprint}|${it.key.uid}|${it.key.name}|${it.key.email}|${it.key.created}|${it.key.expires}|${it.key.length}|${int(it.key.revoked)}')
}

fn compare_signature_check(mut native engine.Handle, reference &Handle, pkg &Package, path string, embedded ?string) ![]engine.SigResult {
	if expected := pkg.check_pgp_signature() {
		defer { expected.cleanup() or { eprintln(err) } }
		actual := native.check_signature(path, embedded)!
		assert native_signature_results(actual) == c_signature_results(expected)
		return actual
	}
	want := reference.errno()
	native.check_signature(path, embedded) or {
		assert int(native.errno()) == int(want), '${want}: ${err.msg()}'
		return []engine.SigResult{}
	}
	assert false, 'native check unexpectedly succeeded'
	return []engine.SigResult{}
}

fn compare_signature_load(mut native engine.Handle, reference &Handle, path string, level int) ! {
	if expected := reference.pkg_load(path, 1, level) {
		defer { expected.free_pkg() or { eprintln(err) } }
		actual := native.load_package(path, true, u32(level))!
		assert actual.validation == u32(expected.get_validation())
		assert actual.name == expected.get_name()
		return
	}
	want := reference.errno()
	native.load_package(path, true, u32(level)) or {
		assert int(native.errno()) == int(want), 'level ${level}: ${want}: ${err.msg()}'
		return
	}
	assert false, 'native package load unexpectedly succeeded at level ${level}'
}

fn compare_database_signature_policy(mut native engine.Handle, reference &Handle, level int) ! {
	expected := reference.register_syncdb('policy', level)!
	defer { expected.unregister() or { eprintln(err) } }
	want := reference.errno()
	mut actual := native.register_syncdb('policy', u32(level))!
	defer { actual.unregister() or { eprintln(err) } }
	assert int(native.errno()) == int(want)
	if valid := expected.get_valid() {
		assert actual.get_valid()! == valid
		return
	}
	want_cached := reference.errno()
	actual.get_valid() or {
		assert int(native.errno()) == int(want_cached)
		return
	}
	assert false, 'native database validation unexpectedly succeeded at level ${level}'
}

fn test_signature_decoding_and_valid_issuer_extraction_match_libalpm() ! {
	for sample in ['', 'Zg==', 'Zm8=', 'Zm9v', 'Zm9v\r\n', 'Zg\n\n', 'Zm8\n', 'AA==', 'AAA=', 'AAAA',
		'Zg', 'Zg=', 'Zg= ', 'Zg==\r', '=AAA', 'AAAA====', 'Zg==A', 'é', 'AAAA\x00ignored'] {
		mut want_data := &u8(unsafe { nil })
		mut want_length := uint(0)
		status := C.oracle_alpm_decode_signature(sample.str, &want_data, &want_length)
		defer { C.free(want_data) }
		mut actual_length := uint(999)
		if actual := facade.decode_signature(sample, &actual_length) {
			defer { C.free(actual) }
			assert status == 0, sample
			assert actual_length == want_length, sample
			assert unsafe { actual.vbytes(int(actual_length)) } == unsafe { want_data.vbytes(int(want_length)) }, sample
		} else {
			assert status != 0, sample
			assert actual_length == 0
		}
	}
	mut length := uint(999)
	empty := facade.decode_signature('\n\n\n\n', &length)!
	assert length == 0
	C.free(empty)
	dir := os.join_path(os.vtmp_dir(), 'alpm-sig-packets-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	public := facade.initialize('/', dir)!
	defer { public.release() or { eprintln(err) } }
	body := [u8(4), 0, 1, 8, 0, 0, 0, 10, 9, 16, 1, 2, 3, 4, 5, 6, 7, 8, 0, 0]
	for header in [[u8(0xc2), 20], [u8(0xc2), 255, 0, 0, 0, 20], [u8(0x88), 20], [u8(0x89), 0,
		20], [u8(0x8a), 0, 0, 0, 20]] {
		mut packet := header.clone()
		packet << body
		for data in [packet, packet.repeat(2)] {
			mut expected := &List(unsafe { nil })
			assert C.oracle_alpm_extract_keyid(handle, c'fixture', data.data, uint(data.len), &expected) == 0
			mut actual := public.extract_keyid('fixture', data.data, uint(data.len))!
			assert actual.strs() == expected.strs()
			assert actual.strs() == engine.extract_key_ids(data)!
			expected.free_inner(C.free)
			expected.free()
			actual.free_inner(C.free)
			actual.free()
		}
	}
}

fn test_native_gpgme_verification_matches_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-gpg-parity-${os.getpid()}')
	home := os.join_path(dir, 'keys')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	defer { signaturefixtures.cleanup(home) or { eprintln(err) } }
	ring := signaturefixtures.create(home)!
	path := os.join_path(dir, 'package.pkg.tar')
	archivefixtures.write(path, [archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = signature-fixture\npkgver = 1-1\n' }], false)!
	ring.sign(path, [ring.fingerprint], false)!
	old := initialize('/', dir)!
	defer { old.release() or { eprintln(err) } }
	old.option_set_gpgdir(home)!
	pkg := old.pkg_load(path, 0, 0)!
	defer { pkg.free_pkg() or { eprintln(err) } }
	mut native := engine.initialize('/', dir)!
	defer { native.release() or { eprintln(err) } }
	native.set_string_option(.gpgdir, home)!
	policy_path := os.join_path(dir, 'sync', 'policy.db')
	archivefixtures.write(policy_path, [archivefixtures.Entry{ name: 'app-1-1/desc', text: '%DESC%\nApp\n\n' }], false)!
	ring.sign(policy_path, [ring.fingerprint], false)!
	for trust in [2, 3, 4, 5, 6] {
		ring.trust(ring.fingerprint, trust)!
		results := compare_signature_check(mut native, old, pkg, path, none)!
		assert results.len == 1
		for level in [0, 1, 3, 5, 7, 9, 11, 13, 15] {
			compare_signature_load(mut native, old, path, level)!
			compare_database_signature_policy(mut native, old, level << 10)!
		}
	}
	data := os.read_bytes(path + '.sig')!
	encoded := base64.encode(data)
	archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), [archivefixtures.Entry{ name: 'signature-fixture-1-1/desc', text: '%FILENAME%\npackage.pkg.tar\n\n%PGPSIG%\n${encoded}\n\n' }], false)!
	old_dir := os.getwd()
	os.chdir(dir)!
	defer { os.chdir(old_dir) or { eprintln(err) } }
	db := old.register_syncdb('core', 0)!
	embedded_pkg := db.get_pkg('signature-fixture') or { return error('embedded signature package missing') }
	compare_signature_check(mut native, old, embedded_pkg, path, encoded)!
	second := ring.generate('Second ALPM Fixture <second-alpm@example.invalid>')!
	ring.sign(path, [ring.fingerprint, second], false)!
	assert compare_signature_check(mut native, old, pkg, path, none)!.len == 2
	compare_signature_load(mut native, old, path, 1)!
	ring.sign(path, [ring.fingerprint], true)!
	assert compare_signature_check(mut native, old, pkg, path, none)![0].status == .valid
	compare_signature_load(mut native, old, path, 1)!
	ring.gpg(['--yes', '--edit-key', ring.fingerprint, 'disable', 'save'])!
	assert compare_signature_check(mut native, old, pkg, path, none)![0].status == .key_disabled
	compare_signature_load(mut native, old, path, 15)!
	ring.gpg(['--yes', '--edit-key', ring.fingerprint, 'enable', 'save'])!
	past := time.now().unix() - 172800
	expired := ring.generate_at('Expired Fixture <expired@example.invalid>', past, '1d')!
	ring.trust(expired, 6)!
	ring.sign_at(path, expired, past + 3600, '0')!
	expired_result := compare_signature_check(mut native, old, pkg, path, none)![0]
	assert expired_result.status == .key_expired
	assert expired_result.validity == .unknown, expired_result.str()
	assert !native.check_signature_policy(path, none, engine.SignaturePolicy{})!.valid
	assert native.check_signature_policy(path, none, engine.SignaturePolicy{ unknown: true })!.valid
	timeless := ring.generate_at('Expired Signature Fixture <expired-signature@example.invalid>', past, '0')!
	ring.trust(timeless, 6)!
	ring.sign_at(path, timeless, past + 3600, '1d')!
	assert compare_signature_check(mut native, old, pkg, path, none)![0].status == .sig_expired
	assert !native.check_signature_policy(path, none, engine.SignaturePolicy{ marginal: true, unknown: true })!.valid
	ring.sign(path, [ring.fingerprint], false)!
	os.write_file(path, 'tampered')!
	assert compare_signature_check(mut native, old, pkg, path, none)![0].status == .invalid
	compare_signature_load(mut native, old, path, 1)!
	compare_signature_load(mut native, old, path, 15)!
	os.rm(path + '.sig')!
	compare_signature_check(mut native, old, pkg, path, none)!
	for level in [0, 1, 3, 15] { compare_signature_load(mut native, old, path, level)! }
	os.rm(policy_path + '.sig')!
	for level in [0, 1, 3, 15] { compare_database_signature_policy(mut native, old, level << 10)! }
	os.write_file(path + '.sig', '')!
	compare_signature_check(mut native, old, pkg, path, none)!
}
