module archivefixtures

import compress.gzip
import os
import strconv

pub struct Entry {
pub:
	name      string
	text      string
	directory bool
	mode      u32
	symlink   string
	hardlink  string
	uid       u32
	gid       u32
	mtime     u64
	typeflag  u8
}

fn number(mut header []u8, offset int, width int, value u64) {
	digits := strconv.format_uint(value, 8)
	assert digits.len < width
	for i in 0 .. width - 1 { header[offset + i] = `0` }
	copy(mut header[offset + width - 1 - digits.len..offset + width - 1], digits.bytes())
}

// a small independent ustar writer keeps archive tests hermetic.
pub fn tar_bytes(entries []Entry) []u8 {
	mut data := []u8{}
	for entry in entries {
		assert entry.name.len <= 100
		mut header := []u8{len: 512}
		copy(mut header[..100], entry.name.bytes())
		number(mut header, 100, 8, if entry.mode != 0 {
			u64(entry.mode)
		} else if entry.directory {
			u64(0o755)
		} else {
			u64(0o644)
		})
		number(mut header, 108, 8, u64(entry.uid))
		number(mut header, 116, 8, u64(entry.gid))
		number(mut header, 124, 12, u64(entry.text.len))
		number(mut header, 136, 12, entry.mtime)
		for i in 148 .. 156 { header[i] = ` ` }
		header[156] = if entry.typeflag != 0 {
			entry.typeflag
		} else if entry.directory {
			`5`
		} else if entry.symlink != '' {
			`2`
		} else if entry.hardlink != '' {
			`1`
		} else {
			`0`
		}
		linkname := if entry.symlink != '' { entry.symlink } else { entry.hardlink }
		assert linkname.len <= 100
		copy(mut header[157..257], linkname.bytes())
		copy(mut header[257..263], 'ustar\x00'.bytes())
		copy(mut header[263..265], '00'.bytes())
		mut checksum := u64(0)
		for c in header { checksum += c }
		number(mut header, 148, 7, checksum)
		header[155] = ` `
		data << header
		data << entry.text.bytes()
		padding := (512 - entry.text.len % 512) % 512
		data << []u8{len: padding}
	}
	data << []u8{len: 1024}
	return data
}

pub fn write(path string, entries []Entry, compressed bool) ! {
	plain := tar_bytes(entries)
	data := if compressed { gzip.compress(plain)! } else { plain }
	os.write_file_array(path, data)!
}
