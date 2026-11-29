// status and trust policy follow pacman lib/libalpm/signing.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

pub enum SigStatus {
	valid
	key_expired
	sig_expired
	key_unknown
	key_disabled
	invalid
}

pub enum SigValidity {
	full
	marginal
	never
	unknown
}

pub struct PGPKey {
pub:
	known       bool
	fingerprint string
	uid         string
	name        string
	email       string
	created     i64
	expires     i64
	length      u32
	revoked     bool
}

pub struct SigResult {
pub:
	key      PGPKey
	status   SigStatus
	validity SigValidity
}

pub struct SignaturePolicy {
pub:
	optional bool
	marginal bool
	unknown  bool
}

pub struct SignatureReport {
pub:
	results []SigResult
	valid   bool
	missing bool
}

pub fn signature_acceptable(result SigResult, policy SignaturePolicy) bool {
	if result.status !in [.valid, .key_expired] { return false }
	return match result.validity {
		.full { true }
		.marginal { policy.marginal }
		.unknown { policy.unknown }
		.never { false }
	}
}

pub fn (mut handle Handle) check_signature_policy(path string, embedded ?string, policy SignaturePolicy) !SignatureReport {
	results := handle.check_signature(path, embedded) or {
		if err.code() == int(Errno.sig_missing) {
			if policy.optional {
				handle.log(.debug, 'missing optional signature\n')
				handle.last_error = .ok
				handle.last_detail_valid = false
				return SignatureReport{ valid: true, missing: true }
			}
			handle.log(.debug, 'missing required signature\n')
		} else {
			handle.log(.debug, 'signature check failed\n')
		}
		return err
	}
	mut valid := true
	for result in results {
		if result.status in [.valid, .key_expired] {
			handle.log(.debug, 'signature is valid\n')
			message := match result.validity {
				.full { 'signature is fully trusted' }
				.marginal { 'signature is marginal trust' }
				.unknown { 'signature is unknown trust' }
				.never { 'signature should never be trusted' }
			}
			handle.log(.debug, message + '\n')
		} else {
			handle.log(.debug, 'signature is not valid\n')
		}
		if !signature_acceptable(result, policy) {
			valid = false
			break
		}
	}
	return SignatureReport{ results: results, valid: valid }
}
