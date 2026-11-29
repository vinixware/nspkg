module engine

import nspkg.tests.archivefixtures
import nspkg.tests.signaturefixtures
import encoding.base64
import os

struct KeyImportAnswers {
mut:
	seen        []string
	accept      bool
	public_key  string
	ring        signaturefixtures.Keyring
	fingerprint string
}

fn import_fixture_key(context voidptr, uid string, fingerprint string) bool {
	mut answers := unsafe { &KeyImportAnswers(context) }
	answers.seen << '${uid}|${fingerprint}'
	if !answers.accept { return false }
	answers.ring.gpg(['--import', answers.public_key]) or {
		eprintln(err)
		return false
	}
	answers.ring.trust(answers.fingerprint, 6) or {
		eprintln(err)
		return false
	}
	return true
}

fn test_package_checksum_signature_precedence_and_validation_bits() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-validation-${os.getpid()}')
	home := os.join_path(dir, 'keys')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	defer { signaturefixtures.cleanup(home) or { eprintln(err) } }
	ring := signaturefixtures.create(home)!
	path := os.join_path(dir, 'package.tar')
	archivefixtures.write(path, [archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = app\npkgver = 1-1\n' }], false)!
	ring.sign(path, [ring.fingerprint], false)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	handle.set_string_option(.gpgdir, home)!
	assert handle.load_package(path, true, 1)!.validation == 8
	assert handle.load_package(path, true, 0)!.validation == 1
	mut pkg := Package{ has_sha256sum: true, sha256sum: compute_sha256sum(path) or { return error('checksum failed') } }
	assert handle.validate_package(path, &pkg, 0)! == 4
	assert handle.validate_package(path, &pkg, 1)! == 12
	pkg.sha256sum = 'incorrect'
	if _ := handle.validate_package(path, &pkg, 1) {
		assert false
	}
	assert handle.errno() == .pkg_invalid_checksum
	pkg.base64_sig = base64.encode(os.read_bytes(path + '.sig')!)
	pkg.has_base64_sig = true
	// an embedded signature replaces the checksum; a detached signature does not.
	assert handle.validate_package(path, &pkg, 1)! == 8
	if _ := handle.validate_package(path, &pkg, 0) {
		assert false
	}
	assert handle.errno() == .pkg_invalid_checksum
	pkg.base64_sig = ''
	if _ := handle.validate_package(path, &pkg, 3) {
		assert false
	}
	assert handle.errno() == .pkg_invalid_sig
	pkg.has_base64_sig = false
	pkg.has_sha256sum = false
	os.rm(path + '.sig')!
	if _ := handle.load_package(path, true, 1) {
		assert false
	}
	assert handle.errno() == .pkg_missing_sig
	assert handle.load_package(path, true, 3)!.validation == 1
	os.write_file(path + '.sig', 'malformed')!
	if _ := handle.load_package(path, true, 3) {
		assert false
	}
	assert handle.errno() == .pkg_invalid_sig
	os.write_file_array(path + '.sig', []u8{len: 16385})!
	if _ := handle.load_package(path, true, 3) {
		assert false
	}
	assert handle.errno() == .pkg_invalid_sig
}

fn test_key_import_questions_and_database_retry_use_isolated_keyrings() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-key-import-${os.getpid()}')
	home := os.join_path(dir, 'signer')
	target_home := os.join_path(dir, 'target')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	defer { signaturefixtures.cleanup(home) or { eprintln(err) } }
	defer { signaturefixtures.cleanup(target_home) or { eprintln(err) } }
	signer := signaturefixtures.create(home)!
	target := signaturefixtures.empty(target_home)!
	public_path := os.join_path(dir, 'fixture-public.asc')
	signer.gpg(['--armor', '--output', public_path, '--export', signer.fingerprint])!
	path := os.join_path(dir, 'sync', 'core.db')
	archivefixtures.write(path, [archivefixtures.Entry{ name: 'app-1-1/desc', text: '%DESC%\nApplication\n\n' }], false)!
	signer.sign(path, [signer.fingerprint], false)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	handle.set_string_option(.gpgdir, target_home)!
	assert !handle.key_in_keychain(signer.fingerprint)!
	mut answers := &KeyImportAnswers{ ring: target, public_key: public_path, fingerprint: signer.fingerprint }
	handle.set_signature_questions(SignatureQuestions{ context: answers, import_key: import_fixture_key })!
	mut db := handle.register_syncdb('core', 1024)!
	if _ := db.get_valid() {
		assert false
	}
	assert handle.errno() == .db_invalid_sig
	assert answers.seen.len == 1
	assert answers.seen[0] == '|${signer.fingerprint}'
	answers.accept = true
	db.invalidate()!
	assert db.get_valid()!
	assert answers.seen.len == 2
	assert db.package_cache()!.map(it.name) == ['app']
	assert handle.key_in_keychain(signer.fingerprint)!
	assert handle.key_in_keychain(signer.fingerprint[signer.fingerprint.len - 16..])!
	// switching keyrings must invalidate the successful lookup cache.
	empty_home := os.join_path(dir, 'empty')
	empty_ring := signaturefixtures.empty(empty_home)!
	defer { signaturefixtures.cleanup(empty_home) or { eprintln(err) } }
	handle.set_string_option(.gpgdir, empty_home)!
	assert !handle.key_in_keychain(signer.fingerprint)!
	package_path := os.join_path(dir, 'package.tar')
	archivefixtures.write(package_path, [archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = app\npkgver = 1-1\n' }], false)!
	signer.sign(package_path, [signer.fingerprint], false)!
	answers.accept = false
	if _ := handle.load_package(package_path, true, 1) {
		assert false
	}
	assert handle.errno() == .pkg_invalid_sig
	answers.accept = true
	answers.ring = empty_ring
	assert handle.load_package(package_path, true, 1)!.validation == 8
	assert answers.seen[2..] == [
		'|${signer.fingerprint[signer.fingerprint.len - 16..]}',
		'|${signer.fingerprint[signer.fingerprint.len - 16..]}',
	]
	assert key_email('a <old> name <final@example.invalid>') or { '' } == 'final@example.invalid'
	assert key_email('no angle brackets') == none
	assert !valid_key_fingerprint('12345678')
	assert !valid_key_fingerprint('Z'.repeat(40))
	assert valid_key_fingerprint(signer.fingerprint)
}
