module engine

import crypto.md5
import crypto.sha256
import os

// a read error must never turn a partial digest into a successful checksum.
pub fn compute_md5sum(filename string) ?string {
	mut file := os.open(filename) or { return none }
	defer { file.close() }
	mut digest := md5.new()
	mut buffer := []u8{len: 32768}
	for {
		n := file.read(mut buffer) or {
			if err is os.Eof { break }
			return none
		}
		digest.write(buffer[..n]) or { return none }
	}
	return digest.sum([]).hex()
}

pub fn compute_sha256sum(filename string) ?string {
	mut file := os.open(filename) or { return none }
	defer { file.close() }
	mut digest := sha256.new()
	mut buffer := []u8{len: 32768}
	for {
		n := file.read(mut buffer) or {
			if err is os.Eof { break }
			return none
		}
		digest.write(buffer[..n]) or { return none }
	}
	return digest.sum([]).hex()
}
