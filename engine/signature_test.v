module engine

import nspkg.tests.signaturefixtures
import encoding.base64
import os

fn test_signature_encoding_and_packet_bounds() ! {
	assert decode_signature('YWJj')! == 'abc'.bytes()
	assert decode_signature('Zg==')! == 'f'.bytes()
	assert decode_signature('Zm8=\r\n')! == 'fo'.bytes()
	assert decode_signature('')!.len == 0
	assert decode_signature('\n\n\n\n')!.len == 0
	for invalid in ['Zg', 'Zg= ', 'Zg==\r', 'Zg===', '=AAA', 'Zg==A', 'é'] {
		if _ := decode_signature(invalid) {
			assert false, invalid
		}
	}
	// two-byte hash prefix follows an unhashed issuer subpacket.
	complete := [u8(0xc2), 20, 4, 0, 1, 8, 0, 0, 0, 10, 9, 16, 1, 2, 3, 4, 5, 6, 7, 8, 0, 0]
	assert extract_key_ids(complete)! == ['0102030405060708']
	assert extract_key_ids(complete.repeat(2))! == ['0102030405060708', '0102030405060708']
	for length in 1 .. complete.len {
		if _ := extract_key_ids(complete[..length]) {
			assert false, length.str()
		}
	}
	assert extract_key_ids([])!.len == 0
	mut wrong_tag := complete.clone()
	wrong_tag[0] = 0xc3
	if _ := extract_key_ids(wrong_tag) {
		assert false
	}
	mut overflowing := complete.clone()
	overflowing[6] = 255
	overflowing[7] = 255
	if _ := extract_key_ids(overflowing) {
		assert false
	}
}

fn test_signature_trust_policy() {
	// full is always accepted; the two policy bits independently admit marginal/unknown.
	allowed := [u32(1), 3, 9, 11]
	for status in [SigStatus.valid, .key_expired, .sig_expired, .key_unknown, .key_disabled, .invalid] {
		for validity in [SigValidity.full, .marginal, .never, .unknown] {
			for marginal in [false, true] {
				for unknown in [false, true] {
					policy_index := int(marginal) + int(unknown) * 2
					valid := int(status) < 2 && allowed[policy_index] & (u32(1) << int(validity)) != 0
					assert signature_acceptable(SigResult{ status: status, validity: validity }, SignaturePolicy{ marginal: marginal, unknown: unknown }) == valid
				}
			}
		}
	}
}

fn test_real_signatures_tampering_trust_and_keyring_isolation() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-sigs-${os.getpid()}')
	home := os.join_path(dir, 'keys')
	empty_home := os.join_path(dir, 'empty')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	defer { signaturefixtures.cleanup(home) or { eprintln(err) } }
	defer { signaturefixtures.cleanup(empty_home) or { eprintln(err) } }
	ring := signaturefixtures.create(home)!
	signaturefixtures.empty(empty_home)!
	path := os.join_path(dir, 'data')
	os.write_file(path, 'signed content\n')!
	ring.sign(path, [ring.fingerprint], false)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	handle.set_string_option(.gpgdir, home)!
	results := handle.check_signature(path, none)!
	assert results.len == 1
	assert results[0].status == .valid
	assert results[0].validity == .full
	assert results[0].key.fingerprint == ring.fingerprint
	assert results[0].key.known
	assert results[0].key.email == 'alpm-fixture@example.invalid'
	data := os.read_bytes(path + '.sig')!
	assert extract_key_ids(data)! == [ring.fingerprint[ring.fingerprint.len - 16..]]
	assert handle.check_signature(path, base64.encode(data))! == results
	assert handle.check_signature_policy(path, none, SignaturePolicy{})!.valid
	mut other := initialize('/', dir)!
	defer { other.release() or { eprintln(err) } }
	other.set_string_option(.gpgdir, empty_home)!
	unknown := other.check_signature(path, none)!
	assert unknown[0].status == .key_unknown
	assert !unknown[0].key.known
	assert !other.check_signature_policy(path, none, SignaturePolicy{ unknown: true })!.valid
	assert handle.check_signature(path, none)![0].status == .valid
	mut observed := []SigValidity{}
	for ownertrust in [2, 3, 4, 5, 6] {
		ring.trust(ring.fingerprint, ownertrust)!
		report := handle.check_signature(path, none)!
		if report[0].validity !in observed { observed << report[0].validity }
		assert report[0].status == .valid
	}
	assert observed.len == 4, observed.str()
	ring.trust(ring.fingerprint, 6)!
	ring.gpg(['--yes', '--edit-key', ring.fingerprint, 'disable', 'save'])!
	assert handle.check_signature(path, none)![0].status == .key_disabled
	ring.gpg(['--yes', '--edit-key', ring.fingerprint, 'enable', 'save'])!
	os.write_file(path, 'tampered content\n')!
	assert handle.check_signature(path, none)![0].status == .invalid
	assert !handle.check_signature_policy(path, none, SignaturePolicy{ marginal: true, unknown: true })!.valid
	os.rm(path + '.sig')!
	if _ := handle.check_signature(path, none) {
		assert false
	}
	assert handle.errno() == .sig_missing
	assert handle.check_signature_policy(path, none, SignaturePolicy{ optional: true })!.valid
	if _ := handle.check_signature(path, '') {
		assert false
	}
	assert handle.errno() == .gpgme
	if _ := handle.check_signature(path, '????') {
		assert false
	}
	assert handle.errno() == .sig_invalid
}
