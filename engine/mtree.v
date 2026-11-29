// behavior referenced to pacman lib/libalpm/be_package.c and filelist.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

fn C.archive_entry_uid(&C.Archive_entry) i64
fn C.archive_entry_gid(&C.Archive_entry) i64
fn C.archive_entry_mtime(&C.Archive_entry) i64
fn C.archive_entry_symlink(&C.Archive_entry) &char
fn C.archive_entry_digest(&C.Archive_entry, int) &u8

pub struct MtreeRecord {
pub:
	path    string
	size    i64
	mode    u32
	uid     i64
	gid     i64
	mtime   i64
	symlink string
	sha256  string
}

fn open_mtree(data []u8) !ArchiveReader {
	mut reader := new_archive_reader(true)!
	// Keep the backing array rooted until libarchive closes; parsing never mutates it.
	reader.memory = data
	if C.archive_read_open_memory(reader.handle, reader.memory.data, uint(reader.memory.len)) != C.ARCHIVE_OK {
		return reader.close_error(reader.archive_error('open mtree'))
	}
	return reader
}

pub fn read_mtree(data []u8) ![]MtreeRecord {
	mut reader := open_mtree(data)!
	entries := parse_mtree(mut reader) or { return reader.close_error(err) }
	reader.close()!
	return entries
}

fn (mut pkg Package) load_mtree_files(mut archive_reader ArchiveReader) ! {
	data := archive_reader.read_all(false) or {
		pkg.local_metadata_log(.debug, localized_message('error while reading package %s: %s\n', pkg.filename, archive_reader.archive_detail()))
		return err
	}
	mut reader := new_archive_reader(true)!
	reader.memory = data
	if C.archive_read_open_memory(reader.handle, reader.memory.data, uint(reader.memory.len)) != C.ARCHIVE_OK {
		pkg.local_metadata_log(.debug, localized_message('error while reading mtree of package %s: %s\n', pkg.filename, reader.archive_detail()))
		return reader.close_error(reader.archive_error('open mtree'))
	}
	// Commit only after a complete mtree so the archive scan can resume on errors.
	mut files := []PackageFile{}
	mut has_scriptlet := false
	for {
		entry := reader.read_record(true) or {
			pkg.local_metadata_log(.debug, localized_message('error while reading mtree of package %s: %s\n', pkg.filename, reader.archive_detail()))
			return reader.close_error(err)
		}
		if entry.eof { break }
		if entry.name in ['.INSTALL', '.NSPKG-HOOK'] { has_scriptlet = true }
		if entry.name.starts_with('.') { continue }
		files << package_file(entry.name, entry.size, entry.mode)
	}
	reader.close()!
	pkg.local_metadata_log(.debug, 'finished mtree reading for ${pkg.filename}\n')
	pkg.files = files
	pkg.scriptlet = pkg.scriptlet || has_scriptlet
}

fn parse_mtree(mut reader ArchiveReader) ![]MtreeRecord {
	mut out := []MtreeRecord{}
	for {
		entry := reader.read_record(true)!
		if entry.eof { break }
		target := C.archive_entry_symlink(entry.entry)
		digest := C.archive_entry_digest(entry.entry, C.ARCHIVE_ENTRY_DIGEST_SHA256)
		bytes := if digest == unsafe { nil } {
			[]u8{}
		} else {
			// The digest remains valid until the next archive header is read.
			unsafe { digest.vbytes(32) }
		}
		out << MtreeRecord{
			path:    entry.name
			size:    entry.size
			mode:    entry.mode
			uid:     C.archive_entry_uid(entry.entry)
			gid:     C.archive_entry_gid(entry.entry)
			mtime:   C.archive_entry_mtime(entry.entry)
			symlink: if target == unsafe { nil } { '' } else { unsafe { tos_clone(&u8(target)) } }
			sha256:  if bytes.len == 0 || bytes.all(it == 0) { '' } else { bytes.hex() }
		}
	}
	return out
}

fn package_file(path string, size i64, mode u32) PackageFile {
	name := if mode & 0o170000 == 0o040000 && !path.ends_with('/') { path + '/' } else { path }
	return PackageFile{ name: name, size: size, mode: mode }
}
