// public signature lists retain the actual GPGME key and its borrowed strings.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

// each non-null key_data entry owns one reference to release or transfer exactly once.
pub struct SignatureVerification {
pub:
	results  []SigResult
	key_data []voidptr
}

pub struct SignatureKeyView {
pub:
	fingerprint &u8 = unsafe { nil }
	uid         &u8 = unsafe { nil }
	name        &u8 = unsafe { nil }
	email       &u8 = unsafe { nil }
}

fn C.gpgme_key_ref(&C._gpgme_key)

pub fn release_signature_keys(keys []voidptr) {
	for key in keys { release_signature_key(key) }
}

pub fn release_signature_key(key voidptr) {
	if key != unsafe { nil } { C.gpgme_key_unref(unsafe { &C._gpgme_key(key) }) }
}

pub fn signature_key_view(data voidptr) SignatureKeyView {
	key := unsafe { &C._gpgme_key(data) }
	if key == unsafe { nil } || key.subkeys == unsafe { nil } || key.uids == unsafe { nil } {
		return SignatureKeyView{}
	}
	return SignatureKeyView{
		fingerprint: unsafe { &u8(key.subkeys.fpr) }
		uid:         unsafe { &u8(key.uids.uid) }
		name:        unsafe { &u8(key.uids.name) }
		email:       unsafe { &u8(key.uids.email) }
	}
}

pub fn (mut handle Handle) check_signature_owned(filename string, embedded ?string) !SignatureVerification {
	handle.check()!
	return handle.verify_signature(filename, embedded, true) or {
		handle.log_signature_error(err)
		return err
	}
}

fn (handle &Handle) log_signature_error(problem IError) {
	if problem is AlpmError {
		if problem.kind == .gpgme {
			handle.log(.error, localized_message('GPGME error: %s\n', problem.detail))
		}
	}
}
