// v4 binary-document issuer extraction follows pacman signing.c and RFC 4880.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import encoding.hex

fn (handle &Handle) log_signature_format_error(identifier string, problem IError) {
	unsupported := if problem is AlpmError {
		problem.detail in ['partial signature packets are unsupported',
			'indeterminate signature packets are unsupported',
			'only v4 binary-document signatures are supported']
	} else {
		false
	}
	message := if unsupported {
		'%s: unsupported signature format\n'
	} else {
		'%s: signature format error\n'
	}
	handle.log(.error, localized_message(message, c_string_prefix(identifier)))
}

pub fn (mut handle Handle) extract_signature_key_ids(identifier string, data []u8) ![]string {
	handle.require_live()!
	return extract_key_ids(data) or {
		handle.log_signature_format_error(identifier, err)
		// signing.c reports parser failures without changing the handle's previous errno.
		return AlpmError{ kind: handle.last_error }
	}
}

fn signature_number(data []u8, position int, width int, limit int) !u64 {
	if width < 1 || position < 0 || position > limit || width > limit - position {
		return AlpmError{ kind: .sig_invalid, detail: 'truncated signature packet' }
	}
	mut result := u64(0)
	for offset in 0 .. width { result = (result << 8) | u64(data[position + offset]) }
	return result
}

fn signature_subpacket_keys(data []u8, start int, end int) ![]string {
	mut position := start
	for position < end {
		first := int(data[position])
		position++
		mut length := u64(first)
		if first >= 192 && first < 255 {
			length = u64((first - 192) << 8) + signature_number(data, position, 1, end)! + 192
			position++
		} else if first == 255 {
			length = signature_number(data, position, 4, end)!
			position += 4
		}
		if length == 0 || length > u64(end - position) {
			return AlpmError{ kind: .sig_invalid, detail: 'invalid signature subpacket length' }
		}
		if data[position] == 16 {
			if length < 9 {
				return AlpmError{ kind: .sig_invalid, detail: 'truncated issuer key ID' }
			}
			return [hex.encode(data[position + 1..position + 9]).to_upper()]
		}
		position += int(length)
	}
	return []string{}
}

pub fn extract_key_ids(data []u8) ![]string {
	mut keys := []string{}
	mut position := 0
	for position < data.len {
		header := data[position]
		position++
		if header & 0x80 == 0 {
			return AlpmError{ kind: .sig_invalid, detail: 'invalid signature packet header' }
		}
		mut length := u64(0)
		if header & 0x40 != 0 {
			if header & 0x3f != 2 {
				return AlpmError{ kind: .sig_invalid, detail: 'packet is not a signature' }
			}
			first := int(signature_number(data, position, 1, data.len)!)
			position++
			if first < 192 {
				length = u64(first)
			} else if first < 224 {
				length = u64((first - 192) << 8) + signature_number(data, position, 1, data.len)! + 192
				position++
			} else if first == 255 {
				length = signature_number(data, position, 4, data.len)!
				position += 4
			} else {
				return AlpmError{ kind: .sig_invalid, detail: 'partial signature packets are unsupported' }
			}
		} else {
			if (header >> 2) & 0xf != 2 {
				return AlpmError{ kind: .sig_invalid, detail: 'packet is not a signature' }
			}
			width := match header & 3 {
				0 { 1 }
				1 { 2 }
				2 { 4 }
				else {
					return AlpmError{ kind: .sig_invalid, detail: 'indeterminate signature packets are unsupported' }
				}
			}
			length = signature_number(data, position, width, data.len)!
			position += width
		}
		if length < 10 || length > u64(data.len - position) {
			return AlpmError{ kind: .sig_invalid, detail: 'invalid signature packet length' }
		}
		end := position + int(length)
		if data[position] != 4 {
			return AlpmError{ kind: .sig_invalid, detail: 'only v4 binary-document signatures are supported' }
		}
		if data[position + 1] != 0 {
			return AlpmError{ kind: .sig_invalid, detail: 'signature is not a binary document' }
		}
		position += 4
		hashed_length := int(signature_number(data, position, 2, end)!)
		position += 2
		if hashed_length > end - position - 4 {
			return AlpmError{ kind: .sig_invalid, detail: 'invalid hashed subpacket area' }
		}
		keys << signature_subpacket_keys(data, position, position + hashed_length)!
		position += hashed_length
		unhashed_length := int(signature_number(data, position, 2, end)!)
		position += 2
		if unhashed_length > end - position - 2 {
			return AlpmError{ kind: .sig_invalid, detail: 'invalid unhashed subpacket area' }
		}
		keys << signature_subpacket_keys(data, position, position + unhashed_length)!
		position = end
	}
	return keys
}
