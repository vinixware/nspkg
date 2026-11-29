// libarchive supplies codecs and archive records; package/database policy stays in V.
module engine

import os

#flag -larchive
#include <archive.h>
#include <archive_entry.h>

struct C.Archive {}

struct C.Archive_entry {}

fn C.archive_read_new() &C.Archive
fn C.archive_read_support_filter_all(&C.Archive) int
fn C.archive_read_support_format_all(&C.Archive) int
fn C.archive_read_support_format_mtree(&C.Archive) int
fn C.archive_read_open_memory(&C.Archive, voidptr, uint) int
fn C.archive_read_open_filename(&C.Archive, &u8, uint) int
fn C.archive_read_open_fd(&C.Archive, i32, uint) int
fn C.archive_read_next_header(&C.Archive, &&C.Archive_entry) int
fn C.archive_read_data(&C.Archive, voidptr, uint) i64
fn C.archive_read_data_skip(&C.Archive) int
fn C.archive_read_free(&C.Archive) int
fn C.archive_error_string(&C.Archive) &char
fn C.archive_entry_pathname(&C.Archive_entry) &char
fn C.archive_entry_mode(&C.Archive_entry) u32
fn C.archive_entry_size(&C.Archive_entry) i64

struct ArchiveReader {
mut:
	handle    &C.Archive = unsafe { nil }
	warnings  []string
	memory    []u8
	fd        i32 = -1
	file_size i64
}

struct ArchiveOpenError {
	kind        Errno
	system_code int
	message     string
}

fn (problem ArchiveOpenError) msg() string { return problem.message }

fn (problem ArchiveOpenError) code() int { return int(problem.kind) }

fn (mut reader ArchiveReader) owned_open_error(kind Errno, system_code int, problem IError) IError {
	detail := reader.close_error(problem)
	return ArchiveOpenError{ kind: kind, system_code: system_code, message: detail.msg() }
}

fn open_handle_archive(path string, owner &Handle, kind Errno) !ArchiveReader {
	C.errno = 0
	mut reader := new_archive_reader(false) or {
		return ArchiveOpenError{ kind: .libarchive, system_code: int(C.errno), message: err.msg() }
	}
	owner.log(.debug, 'opening archive ${path}\n')
	mut fd := i32(-1)
	for {
		fd = C.open(unsafe { &char(path.str) }, C.O_RDONLY | C.O_CLOEXEC)
		if fd >= 0 || C.errno != C.EINTR { break }
	}
	if fd < 0 {
		problem := os.last_error()
		owner.log(.error, localized_message('could not open file %s: %s\n', path, problem.msg()))
		return reader.owned_open_error(kind, problem.code(), problem)
	}
	reader.fd = fd
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 {
		problem := os.last_error()
		owner.log(.error, localized_message('could not stat file %s: %s\n', path, problem.msg()))
		return reader.owned_open_error(kind, problem.code(), problem)
	}
	reader.file_size = i64(info.st_size)
	// archive_fgets chooses newline before NUL within each block, so size affects metadata.
	block_size := if info.st_blksize > u64(C.BUFSIZ) {
		uint(info.st_blksize)
	} else {
		uint(C.BUFSIZ)
	}
	if C.archive_read_open_fd(reader.handle, fd, block_size) != C.ARCHIVE_OK {
		code := int(C.errno)
		detail := reader.archive_detail()
		owner.log(.error, localized_message('could not open file %s: %s\n', path, detail))
		return reader.owned_open_error(kind, code, error(detail))
	}
	return reader
}

struct ArchiveRecord {
	name  string
	size  i64
	mode  u32
	eof   bool
	entry &C.Archive_entry = unsafe { nil }
}

fn (reader &ArchiveReader) archive_detail() string {
	message := C.archive_error_string(reader.handle)
	return if message == unsafe { nil } {
		'unknown libarchive error'
	} else {
		unsafe { tos_clone(&u8(message)) }
	}
}

fn (reader &ArchiveReader) archive_error(action string) IError {
	return error('${action}: ${reader.archive_detail()}')
}

fn (mut reader ArchiveReader) close() ! {
	mut status := int(C.ARCHIVE_OK)
	if reader.handle != unsafe { nil } {
		status = C.archive_read_free(reader.handle)
		reader.handle = unsafe { nil }
	}
	fd := reader.fd
	reader.fd = -1
	if fd >= 0 && C.close(fd) != 0 { return os.last_error() }
	if status != C.ARCHIVE_OK { return error('release archive reader: status ${status}') }
}

fn (mut reader ArchiveReader) close_error(problem IError) IError {
	reader.close() or { return error('${problem}; ${err}') }
	return problem
}

fn new_archive_reader(mtree bool) !ArchiveReader {
	mut reader := ArchiveReader{ handle: C.archive_read_new() }
	if reader.handle == unsafe { nil } { return error('allocate archive reader') }
	status := C.archive_read_support_filter_all(reader.handle)
	if status < C.ARCHIVE_WARN {
		return reader.close_error(reader.archive_error('enable archive filters'))
	}
	if status == C.ARCHIVE_WARN {
		reader.warnings << reader.archive_error('enable archive filters').msg()
	}
	format_status := if mtree {
		C.archive_read_support_format_mtree(reader.handle)
	} else {
		C.archive_read_support_format_all(reader.handle)
	}
	if format_status != C.ARCHIVE_OK {
		return reader.close_error(reader.archive_error('enable archive formats'))
	}
	return reader
}

fn open_archive(path string) !ArchiveReader {
	mut reader := new_archive_reader(false)!
	if C.archive_read_open_filename(reader.handle, path.str, uint(C.BUFSIZ)) != C.ARCHIVE_OK {
		return reader.close_error(reader.archive_error('open ${path}'))
	}
	return reader
}

fn (mut reader ArchiveReader) next_record() !ArchiveRecord {
	return reader.read_record(false)
}

fn (mut reader ArchiveReader) read_record(mtree bool) !ArchiveRecord {
	mut entry := &C.Archive_entry(unsafe { nil })
	status := C.archive_read_next_header(reader.handle, &entry)
	if status == C.ARCHIVE_EOF { return ArchiveRecord{ eof: true } }
	if status != C.ARCHIVE_OK { return reader.archive_error('read archive header') }
	name := C.archive_entry_pathname(entry)
	if name == unsafe { nil } { return error('archive entry has no pathname') }
	return ArchiveRecord{
		name:  if mtree && unsafe { u8(name[0]) == `.` && u8(name[1]) == `/` } {
			unsafe { tos_clone(&u8(name) + 2) }
		} else {
			unsafe { tos_clone(&u8(name)) }
		}
		size:  C.archive_entry_size(entry)
		mode:  C.archive_entry_mode(entry)
		entry: entry
	}
}

fn (mut reader ArchiveReader) skip_data() ! {
	if C.archive_read_data_skip(reader.handle) != C.ARCHIVE_OK {
		return reader.archive_error('skip archive entry')
	}
}

fn (mut reader ArchiveReader) read_metadata() !string {
	return reader.read_all(true)!.bytestr()
}

fn (mut reader ArchiveReader) read_all(check_lines bool) ![]u8 {
	mut data := []u8{}
	mut buffer := []u8{len: 32768}
	mut line_length := 0
	for {
		count := C.archive_read_data(reader.handle, buffer.data, uint(buffer.len))
		if count < 0 { return reader.archive_error('read archive metadata') }
		if count == 0 { break }
		if check_lines {
			for c in buffer[..int(count)] {
				if c == `\n` { line_length = 0 } else { line_length++ }
				if line_length > 512 * 1024 {
					return error('archive metadata line exceeds 512 KiB')
				}
			}
		}
		data << buffer[..int(count)]
	}
	return data
}
