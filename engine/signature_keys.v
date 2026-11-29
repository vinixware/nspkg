// key lookup and import follow pacman signing.c, with handle-local contexts.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os

pub type ImportKeyQuestion = fn (voidptr, string, string) bool

pub struct SignatureQuestions {
pub:
	context    voidptr
	import_key ImportKeyQuestion = unsafe { nil }
}

pub fn (mut handle Handle) set_signature_questions(questions SignatureQuestions) ! {
	handle.check()!
	handle.signature_questions = questions
}

pub fn (mut handle Handle) key_in_keychain(fingerprint string) !bool {
	handle.check()!
	fpr := c_string_prefix(fingerprint)
	if fpr == '' { return handle.fail(.wrong_args, 'empty key fingerprint') }
	return handle.lookup_key_in_keychain(fpr, false)
}

fn (mut handle Handle) lookup_key_in_keychain(fpr string, quiet bool) !bool {
	if handle.known_keys[fpr] {
		if !quiet { handle.log(.debug, 'key ${fpr} found in cache\n') }
		return true
	}
	context := handle.signature_context() or {
		if !quiet && !handle.signature_initialized { handle.log_signature_error(err) }
		return err
	}
	defer { C.gpgme_release(context) }
	mut key := &C._gpgme_key(unsafe { nil })
	defer { if key != unsafe { nil } { C.gpgme_key_unref(key) } }
	if !quiet { handle.log(.debug, 'looking up key ${fpr} locally\n') }
	status := C.gpgme_get_key(context, unsafe { &char(fpr.str) }, &key, 0)
	if gpg_error_code(status) == C.GPG_ERR_EOF {
		if !quiet { handle.log(.debug, 'key lookup failed, unknown key\n') }
		return false
	}
	if gpg_error_code(status) != 0 && !quiet {
		handle.log(.debug, 'gpg error: ${gpg_string(C.gpgme_strerror(status))}\n')
	}
	handle.check_gpg_error(status)!
	if key == unsafe { nil } { return false }
	if key.expired != 0 {
		if !quiet { handle.log(.debug, 'key lookup success, but key is expired\n') }
		return false
	}
	if !quiet { handle.log(.debug, 'key lookup success, key exists\n') }
	handle.known_keys[fpr] = true
	return true
}

fn key_email(uid string) ?string {
	start := uid.last_index('<') or { return none }
	end := uid.last_index('>') or { return none }
	if end <= start { return none }
	return uid[start + 1..end]
}

fn valid_key_fingerprint(fingerprint string) bool {
	return fingerprint.len in [16, 40, 64] && fingerprint.bytes().all(it.is_hex_digit())
}

fn key_matches(key &C._gpgme_key, fingerprint string) bool {
	if key == unsafe { nil } { return false }
	for subkey := key.subkeys; subkey != unsafe { nil }; subkey = subkey.next {
		candidate := gpg_string(subkey.fpr).to_upper()
		if candidate != '' {
			if candidate.ends_with(fingerprint) { return true }
		} else {
			// HKP indexes may expose only an ID; verify the requested fingerprint after import.
			keyid := gpg_string(subkey.keyid).to_upper()
			if keyid.len in [8, 16] && keyid.bytes().all(it.is_hex_digit()) && fingerprint.ends_with(keyid) {
				return true
			}
		}
	}
	return false
}

fn (mut handle Handle) import_key_wkd(email string, fingerprint string) !bool {
	context := handle.signature_context()!
	defer { C.gpgme_release(context) }
	mode := C.gpgme_get_keylist_mode(context) | u32(C.GPGME_KEYLIST_MODE_LOCATE_EXTERNAL)
	handle.check_gpg_error(C.gpgme_set_keylist_mode(context, mode))!
	mut key := &C._gpgme_key(unsafe { nil })
	defer { if key != unsafe { nil } { C.gpgme_key_unref(key) } }
	handle.log(.debug, localized_message('looking up key %s using WKD\n', email))
	status := C.gpgme_get_key(context, unsafe { &char(email.str) }, &key, 0)
	if gpg_error_code(status) == 0 {
		if handle.key_in_keychain(fingerprint)! { return true }
		handle.log(.debug, 'key lookup failed: WKD imported wrong fingerprint or key expired\n')
	}
	handle.log(.debug, localized_message('gpg error: %s\n', gpg_string(C.gpgme_strerror(status))))
	return false
}

fn (mut handle Handle) import_key_keyserver(fingerprint string) !bool {
	mut found := false
	mut imported := false
	defer {
		if !imported {
			detail := if found {
				'could not be imported'
			} else {
				'could not be looked up remotely'
			}
			handle.log(.error, 'key "${fingerprint}" ${detail}\n')
		}
	}
	context := handle.signature_context()!
	defer { C.gpgme_release(context) }
	mode := (C.gpgme_get_keylist_mode(context) & ~u32(C.GPGME_KEYLIST_MODE_LOCAL)) | u32(C.GPGME_KEYLIST_MODE_EXTERN)
	handle.check_gpg_error(C.gpgme_set_keylist_mode(context, mode))!
	mut key := &C._gpgme_key(unsafe { nil })
	defer { if key != unsafe { nil } { C.gpgme_key_unref(key) } }
	query := '0x' + fingerprint
	handle.log(.debug, 'looking up key ${fingerprint} remotely\n')
	mut status := C.gpgme_get_key(context, unsafe { &char(query.str) }, &key, 0)
	if gpg_error_code(status) == C.GPG_ERR_EOF {
		handle.log(.debug, 'key lookup failed, unknown key\n')
		short_query := '0x' + fingerprint[fingerprint.len - 8..]
		handle.log(.debug, 'looking up key ${short_query} remotely\n')
		status = C.gpgme_get_key(context, unsafe { &char(short_query.str) }, &key, 0)
		if gpg_error_code(status) == C.GPG_ERR_EOF {
			handle.log(.debug, 'key lookup failed, unknown key\n')
		}
	}
	if gpg_error_code(status) != 0 {
		handle.log(.debug, 'gpg error: ${gpg_string(C.gpgme_strerror(status))}\n')
	}
	if gpg_error_code(status) == C.GPG_ERR_EOF { return false }
	handle.check_gpg_error(status)!
	// discard unrelated indexes; the local lookup below checks the imported key itself.
	if !key_matches(key, fingerprint) { return false }
	found = true
	uid := if key.uids == unsafe { nil } { '(null)' } else { signature_log_string(key.uids.uid) }
	handle.log(.debug, localized_message('key "%s" on keyserver\n', uid))
	import_context := handle.signature_context()!
	defer { C.gpgme_release(import_context) }
	keys := [key, &C._gpgme_key(unsafe { nil })]
	handle.log(.debug, 'importing key\n')
	status = C.gpgme_op_import_keys(import_context, keys.data)
	handle.check_gpg_error(status)!
	result := C.gpgme_op_import_result(import_context)
	if result == unsafe { nil } || result.considered != 1 || result.imports == unsafe { nil } {
		handle.log(.debug, 'could not import key, 0 results\n')
		return false
	}
	if gpg_error_code(result.imports.result) != 0 {
		handle.log(.debug, 'gpg error: ${gpg_string(C.gpgme_strerror(status))}\n')
	}
	handle.check_gpg_error(result.imports.result)!
	imported = handle.lookup_key_in_keychain(fingerprint, true)!
	return imported
}

pub fn (mut handle Handle) import_key(uid string, fingerprint string) !bool {
	handle.check()!
	fpr := c_string_prefix(fingerprint).to_upper()
	if !valid_key_fingerprint(fpr) { return handle.fail(.wrong_args, 'invalid key fingerprint') }
	home := handle.opts.strings[.gpgdir]
	// modern GnuPG writes a keybox; requiring pubring.gpg rejects working keyrings.
	if home == '' || C.access(unsafe { &char(home.str) }, C.W_OK) != 0 {
		handle.diagnostics << 'keyring is not writable'
		if home != '' {
			handle.log(.debug, '"${home}" is not writable: ${os.last_error().msg()}\n')
		}
		handle.log(.error, localized_message('keyring is not writable\n'))
		return false
	}
	for filename in ['pubring.gpg', 'pubring.kbx'] {
		path := os.join_path(home, filename)
		if os.exists(path) && C.access(unsafe { &char(path.str) }, C.W_OK) != 0 {
			handle.diagnostics << 'keyring is not writable'
			handle.log(.debug, '"${path}" is not writable: ${os.last_error().msg()}\n')
			handle.log(.error, localized_message('keyring is not writable\n'))
			return false
		}
	}
	questions := handle.signature_questions
	if voidptr(questions.import_key) == unsafe { nil } { return false }
	handle.known_keys.delete(fpr)
	known_before := handle.lookup_key_in_keychain(fpr, true)!
	if !questions.import_key(questions.context, uid, fpr) {
		return false
	}
	// a frontend may import a local key while answering the question.
	handle.known_keys.delete(fpr)
	if !known_before && handle.lookup_key_in_keychain(fpr, true)! { return true }
	if email := key_email(c_string_prefix(uid)) {
		if handle.import_key_wkd(email, fpr)! { return true }
	}
	return handle.import_key_keyserver(fpr)!
}

fn (mut handle Handle) retry_signatures(identifier string, results []SigResult, policy SignaturePolicy, mut attempted map[string]bool) bool {
	mut retry := false
	if !policy.optional && results.len == 0 {
		handle.log(.error, localized_message('%s: missing required signature\n', identifier))
	}
	for result in results {
		name := if result.key.uid != '' { result.key.uid } else { result.key.fingerprint }
		match result.status {
			.valid {
				match result.validity {
					.full {}
					.marginal {
						if !policy.marginal {
							handle.log(.error, localized_message('%s: signature from "%s" is marginal trust\n', identifier, name))
						}
					}
					.unknown {
						if !policy.unknown {
							handle.log(.error, localized_message('%s: signature from "%s" is unknown trust\n', identifier, name))
						}
					}
					.never {
						handle.log(.error, localized_message('%s: signature from "%s" should never be trusted\n', identifier, name))
					}
				}
			}
			.key_expired, .sig_expired {
				handle.log(.error, localized_message('%s: signature from "%s" is expired\n', identifier, name))
			}
			.key_disabled {
				handle.log(.error, localized_message('%s: key "%s" is disabled\n', identifier, name))
			}
			.invalid {
				handle.log(.error, localized_message('%s: signature from "%s" is invalid\n', identifier, name))
			}
			.key_unknown {}
		}
		if result.status in [.key_unknown, .key_expired] {
			fingerprint := result.key.fingerprint
			if attempted[fingerprint] { continue }
			attempted[fingerprint] = true
			if result.status == .key_unknown {
				known := handle.key_in_keychain(fingerprint) or {
					handle.diagnostics << err.msg()
					false
				}
				if known {
					continue
				}
				handle.log(.error, localized_message('%s: key "%s" is unknown\n', identifier, name))
			}
			imported := handle.import_key(result.key.uid, fingerprint) or {
				handle.diagnostics << err.msg()
				false
			}
			if imported { retry = true }
		}
		if result.status != .valid || !signature_acceptable(result, policy) {
			handle.diagnostics << '${identifier}: ${result.key.fingerprint}: signature ${result.status}, trust ${result.validity}'
		}
	}
	return retry
}
