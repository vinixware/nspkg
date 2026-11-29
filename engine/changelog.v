// be_package.c keeps the archive and descriptor alive until changelog_close.
module engine

struct FileChangelog {
	archive &C.Archive
	fd      i32
}

pub fn (mut handle Handle) open_file_changelog(path string) voidptr {
	mut reader := open_handle_archive(path, handle, .pkg_open) or {
		handle.fail(unsafe { Errno(err.code()) }, err.msg())
		return unsafe { nil }
	}
	mut entry := &C.Archive_entry(unsafe { nil })
	for C.archive_read_next_header(reader.handle, &entry) == C.ARCHIVE_OK {
		name := C.archive_entry_pathname(entry)
		if name == unsafe { nil } || unsafe { tos_clone(&u8(name)) } != '.CHANGELOG' { continue }
		stream := unsafe { &FileChangelog(C.malloc(sizeof(FileChangelog))) }
		if stream == unsafe { nil } {
			reader.close() or { handle.diagnostics << 'close changelog archive: ${err}' }
			handle.fail(.memory, '')
			return unsafe { nil }
		}
		unsafe { *stream = FileChangelog{ archive: reader.handle, fd: reader.fd } }
		return stream
	}
	reader.close() or { handle.diagnostics << 'close changelog archive: ${err}' }
	C.errno = C.ENOENT
	return unsafe { nil }
}

pub fn (mut handle Handle) read_file_changelog(ptr voidptr, size uint, fp voidptr) uint {
	stream := unsafe { &FileChangelog(fp) }
	count := C.archive_read_data(stream.archive, ptr, size)
	if count < 0 {
		handle.fail(.libarchive, '')
		return 0
	}
	return uint(count)
}

pub fn (mut handle Handle) close_file_changelog(fp voidptr) ! {
	stream := unsafe { &FileChangelog(fp) }
	status := C.archive_read_free(stream.archive)
	// the source ignores close(2)'s status; retain it for verbose housekeeping.
	if C.close(stream.fd) != 0 { handle.diagnostics << 'close changelog descriptor: ${C.errno}' }
	unsafe { C.free(stream) }
	if status != C.ARCHIVE_OK { return handle.error() }
}
