module coracle

import nspkg.tests.archivefixtures
import nspkg.tests.signaturefixtures
import encoding.base64
import json2
import os

fn init_fixture(root string, scenario string, pubkey string, fingerprint string, bytes []u8, sig []u8) !string {
	os.mkdir_all(root)!
	path := os.join_path(root, 'package.pkg.tar')
	os.write_file_array(path, bytes)!
	os.write_file_array(path + '.sig', sig)!
	home := os.join_path(root, 'keys')
	if scenario == 'missing-home' { return home }
	if scenario == 'file-home' {
		os.write_file(home, 'keep this file')!
		return home
	}
	if scenario == 'no-ring' {
		os.mkdir(home)!
		os.chmod(home, 0o700)!
		return home
	}
	ring := signaturefixtures.empty(home)!
	ring.gpg(['--import', pubkey])!
	ring.trust(fingerprint, 6)!
	if scenario != 'modern' {
		ring.gpg(['--output', os.join_path(home, 'pubring.gpg'), '--export'])!
	}
	match scenario {
		'missing-trust' { os.rm(os.join_path(home, 'trustdb.gpg'))! }
		'unreadable-trust' { os.chmod(os.join_path(home, 'trustdb.gpg'), 0)! }
		'unreadable-public' { os.chmod(os.join_path(home, 'pubring.gpg'), 0)! }
		'unreadable-home' { os.chmod(home, 0)! }
		else {}
	}
	return home
}

fn cleanup_init_home(home string) ! {
	if !os.is_dir(home) { return }
	os.chmod(home, 0o700)!
	for name in ['pubring.gpg', 'trustdb.gpg'] {
		file := os.join_path(home, name)
		if os.exists(file) { os.chmod(file, 0o600)! }
	}
	signaturefixtures.cleanup(home)!
}

fn run_init_probe(probe string, backend string, root string, scenario string, mode string, pubkey string, fingerprint string, bytes []u8, sig []u8) ![]string {
	home := os.join_path(root, 'keys')
	defer { cleanup_init_home(home) or { eprintln(err) } }
	defer { cleanup_init_home(home + '-other') or { eprintln(err) } }
	init_fixture(root, scenario, pubkey, fingerprint, bytes, sig)!
	if mode.contains('embedded') {
		os.mkdir_all(os.join_path(root, 'sync'))!
		text := '%NAME%\napp\n\n%VERSION%\n1-1\n\n%FILENAME%\npackage.pkg.tar\n\n%PGPSIG%\n${base64.encode(sig)}\n\n'
		archivefixtures.write(os.join_path(root, 'sync/core.db'), [archivefixtures.Entry{ name: 'app-1-1/desc', text: text }], false)!
	}
	if mode == 'switch' {
		other := signaturefixtures.empty(home + '-other')!
		other.gpg(['--output', os.join_path(other.path, 'pubring.gpg'), '--export'])!
	}
	text := signaturefixtures.command('timeout', ['20s', probe, backend, root, home, mode])!
	result := json2.parse(text)!.as_array().map(it.str())
	if scenario == 'file-home' {
		assert os.read_file(home)! == 'keep this file'
	}
	assert os.read_bytes(os.join_path(root, 'package.pkg.tar'))! == bytes
	assert os.read_bytes(os.join_path(root, 'package.pkg.tar.sig'))! == sig
	return result
}

fn modern_keybox_expected(expected []string) []string {
	// C checks only pubring.gpg and leaves errno set despite successful verification.
	missing := 'log:4:"ROOT/keys/pubring.gpg" is not readable: No such file or directory\n'
	diagnostic := 'log:4:Signature verification will fail!\n'
	warning := "log:2:Public keyring not found; have you run 'pacman-key --init'?\n"
	for message in [missing, diagnostic, warning] {
		assert expected.count(it == message) == 1
	}
	assert expected.count(it.starts_with('result:4:')) == 1
	return expected.filter(it !in [missing, diagnostic, warning]).map(if it.starts_with('result:4:') {
		it.replace('result:4:', 'result:0:')
	} else {
		it
	})
}

fn test_cold_signature_initialization_logs_and_repeated_checks_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-signature-init-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	signer := signaturefixtures.create(os.join_path(base, 'signer'))!
	defer { signaturefixtures.cleanup(signer.path) or { eprintln(err) } }
	pubkey := os.join_path(base, 'public-key')
	signer.gpg(['--output', pubkey, '--export', signer.fingerprint])!
	bytes := archivefixtures.tar_bytes([archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = app\npkgver = 1-1\n' }])
	seed := os.join_path(base, 'seed.pkg.tar')
	os.write_file_array(seed, bytes)!
	signer.sign(seed, [signer.fingerprint], false)!
	sig := os.read_bytes(seed + '.sig')!
	probe := os.join_path(base, 'probe')
	signaturefixtures.command('v', ['-path', os.dir(@VMODROOT) + '|@vlib|@vmodules', '-o', probe,
		os.join_path(@VMODROOT, 'tests/signature_init_probe.v')])!
	mut mismatches := []string{}
	mut strict, safeguards := 0, 0
	for scenario in ['legacy', 'modern', 'no-ring', 'missing-trust', 'unreadable-trust',
		'unreadable-public', 'unreadable-home', 'missing-home', 'file-home'] {
		for mode in ['configured', 'default'] {
			mut expected := []string{}
			for backend in ['reference', 'core', 'public'] {
				root := os.join_path(base, scenario, mode, backend)
				result := run_init_probe(probe, backend, root, scenario, mode, pubkey, signer.fingerprint, bytes, sig)!
				if backend == 'reference' {
					expected = result.clone()
				} else {
					guarded := scenario == 'modern' && mode == 'configured'
					comparison := if guarded { modern_keybox_expected(expected) } else { expected }
					if guarded { safeguards++ } else { strict++ }
					if result != comparison {
						mismatches << '${scenario}/${mode}/${backend}:\n${result}\n!=\n${comparison}'
					}
				}
			}
		}
	}
	assert mismatches.len == 0, mismatches.join('\n')
	assert strict == 34 && safeguards == 2
	mut fault_modes := ['fault-version', 'fault-info', 'fault-check', 'load-version', 'load-info',
		'load-check']
	$if linux {
		// the C oracle's allocation fault uses ELF symbol interposition.
		fault_modes << ['fault-new', 'load-new', 'fault-data-first', 'fault-data-second',
			'fault-data-embedded-first', 'fault-data-embedded-second']
	}
	for mode in fault_modes {
		mut expected := []string{}
		for backend in ['reference', 'core', 'public'] {
			root := os.join_path(base, mode, backend)
			result := run_init_probe(probe, backend, root, 'legacy', mode, pubkey, signer.fingerprint, bytes, sig)!
			if backend == 'reference' {
				expected = result.clone()
				if mode.ends_with('-new') {
					assert expected.count(it == 'new-fail') == 1
				} else if mode.starts_with('fault-data-') {
					assert expected.count(it == 'data-fail') == 1
					releases := if mode.ends_with('-first') { 0 } else { 1 }
					assert expected.count(it == 'data-releases:${releases}') == 1, expected.str()
				} else {
					assert expected.count(it == 'limit:0') == 1 && expected.count(it == 'restore') == 1
				}
				if mode == 'load-new' {
					assert expected.count(it == 'loaded:app:1-1:0') == 2, expected.str()
				} else if mode.starts_with('load-') {
					assert expected.count(it == 'error:37') >= 1, expected.str()
					assert expected.count(it == 'error:37' || it == 'loaded:app:1-1:0') == 2, expected.str()
				} else {
					// GPGME can cache an invalid engine after descriptor exhaustion.
					assert expected.count(it == 'error:54') >= 1, expected.str()
					assert expected.count(it == 'error:54' || it.starts_with('result:0:')) == 2, expected.str()
				}
			} else {
				assert result == expected, '${mode}/${backend}:\n${result}\n!=\n${expected}'
			}
		}
	}
	for backend in ['core', 'public'] {
		for mode in ['reenter', 'reenter-info'] {
			root := os.join_path(base, mode, backend)
			result := run_init_probe(probe, backend, root, 'legacy', mode, pubkey, signer.fingerprint, bytes, sig)!
			assert result.count(it.starts_with('reentry:0:')) == 1, result.str()
			assert result.count(it.starts_with('result:0:')) == 2, result.str()
			assert result.count(it.starts_with('log:4:GPGME version:')) == 2, result.str()
			assert result.count(it.starts_with('log:4:GPGME engine info:')) == 2, result.str()
		}
		changed := run_init_probe(probe, backend, os.join_path(base, 'switch', backend), 'legacy', 'switch', pubkey, signer.fingerprint, bytes, sig)!
		assert changed.count(it.starts_with('log:4:GPGME version:')) == 3, changed.str()
		assert changed.count(it.starts_with('log:4:GPGME engine info:')) == 3, changed.str()
		assert changed.count(it.starts_with("result:0:['0:0:true:")) == 4, changed.str()
		assert changed.count(it.starts_with("result:0:['3:3:false:")) == 2, changed.str()
	}
	root := os.join_path(base, 'failed-probe')
	mut failed := false
	if _ := run_init_probe('/bin/false', 'core', root, 'unreadable-home', 'configured', pubkey, signer.fingerprint, bytes, sig) {
		assert false, 'the failed child was accepted'
	} else {
		failed = true
	}
	assert failed && !os.exists(os.join_path(root, 'keys'))
	assert os.read_bytes(os.join_path(root, 'package.pkg.tar'))! == bytes
	assert os.read_bytes(os.join_path(root, 'package.pkg.tar.sig'))! == sig
}
