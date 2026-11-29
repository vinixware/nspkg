// directory-relative operations keep local db writes within the opened entry.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import crypto.rand
import os

#include "@DIR/native_storage.h"

@[typedef]
struct C.v_alpm_storage_info {
mut:
	mode  u32
	uid   u32
	gid   u32
	links u64
}

@[typedef]
struct C.DIR {}

fn C.v_alpm_storage_stat(i32, &char, &C.v_alpm_storage_info) i32
fn C.v_alpm_storage_next(&C.DIR, &&char) i32
fn C.openat(i32, &char, i32, ...int) i32
fn C.mkdirat(i32, &char, u32) i32
fn C.renameat(i32, &char, i32, &char) i32
fn C.fdopendir(i32) &C.DIR
fn C.closedir(&C.DIR) i32
fn C.fsync(i32) i32
fn C.faccessat(i32, &char, i32, i32) i32

fn local_entry_name(pkg &Package) !string {
	if pkg.metadata_problems().len > 0 || pkg.name.contains('\x00') || pkg.version.contains_any('\x00\r\n') {
		return error('invalid local database package identity')
	}
	return '${pkg.name}-${pkg.version}'
}

fn (mut db Database) open_local_directory() !i32 {
	db.check()!
	if !db.is_local { return db.owner.fail(.wrong_args, 'database is not local') }
	directory := db.path.trim_right('/')
	fd := C.open(unsafe { &char(directory.str) }, C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 { return db.owner.fail(.db_open, os.last_error().msg()) }
	return fd
}

fn (mut db Database) close_local_descriptor(fd i32) {
	if C.close(fd) != 0 {
		db.owner.diagnostics << 'could not close local database descriptor: ${os.last_error().msg()}'
	}
}

fn (mut db Database) prepare_local_package(pkg &Package) ! {
	name := local_entry_name(pkg) or { return db.owner.fail(.db_write, err.msg()) }
	fd := db.open_local_directory()!
	defer { db.close_local_descriptor(fd) }
	old_mask := C.umask(0)
	status := C.mkdirat(fd, unsafe { &char(name.str) }, 0o755)
	problem := os.last_error()
	C.umask(old_mask)
	if status != 0 { return db.owner.fail(.db_write, problem.msg()) }
}

fn (mut db Database) open_local_entry(pkg &Package) !i32 {
	name := local_entry_name(pkg) or { return db.owner.fail(.db_write, err.msg()) }
	parent := db.open_local_directory()!
	defer { db.close_local_descriptor(parent) }
	fd := C.openat(parent, unsafe { &char(name.str) }, C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 { return db.owner.fail(.db_write, os.last_error().msg()) }
	return fd
}

fn (mut db Database) write_local_record(directory i32, name string, text string) ! {
	mut info := C.v_alpm_storage_info{ mode: 0o644, uid: u32(C.geteuid()), gid: u32(C.getegid()), links: 1 }
	mut existing := C.v_alpm_storage_info{}
	if C.v_alpm_storage_stat(directory, unsafe { &char(name.str) }, &existing) == 0 {
		if existing.mode & 0o170000 != 0o100000 || existing.links != 1 {
			return db.owner.fail(.db_write, 'database record is not an unshared regular file')
		}
		// atomic replacement must still honor the original record's write permissions.
		if C.faccessat(directory, unsafe { &char(name.str) }, C.W_OK, C.AT_EACCESS | C.AT_SYMLINK_NOFOLLOW) != 0 {
			return db.owner.fail(.db_write, os.last_error().msg())
		}
		info = existing
	} else if C.errno != C.ENOENT {
		return db.owner.fail(.db_write, os.last_error().msg())
	}
	mut temporary := ''
	mut fd := i32(-1)
	for _ in 0 .. 16 {
		nonce := rand.bytes(12) or { return db.owner.fail(.db_write, err.msg()) }
		temporary = '.alpm-' + nonce.hex()
		fd = C.openat(directory, unsafe { &char(temporary.str) }, C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_NOFOLLOW | C.O_CLOEXEC, 0o600)
		if fd >= 0 { break }
		if C.errno != C.EEXIST { return db.owner.fail(.db_write, os.last_error().msg()) }
	}
	if fd < 0 { return db.owner.fail(.db_write, 'cannot reserve database record') }
	mut committed := false
	defer {
		if fd >= 0 { db.close_local_descriptor(fd) }
		if !committed && C.unlinkat(directory, unsafe { &char(temporary.str) }, 0) != 0 {
			db.owner.diagnostics << 'could not remove temporary database record: ${os.last_error().msg()}'
		}
	}
	mut offset := 0
	for offset < text.len {
		written := C.write(fd, unsafe { text.str + offset }, uint(text.len - offset))
		if written < 0 && C.errno == C.EINTR { continue }
		if written <= 0 { return db.owner.fail(.db_write, os.last_error().msg()) }
		offset += int(written)
	}
	if C.fchown(fd, info.uid, info.gid) != 0 || C.fchmod(fd, info.mode & 0o777) != 0 || C.fsync(fd) != 0 {
		return db.owner.fail(.db_write, os.last_error().msg())
	}
	closed := C.close(fd)
	fd = -1
	if closed != 0 { return db.owner.fail(.db_write, os.last_error().msg()) }
	if C.renameat(directory, unsafe { &char(temporary.str) }, directory, unsafe { &char(name.str) }) != 0 {
		return db.owner.fail(.db_write, os.last_error().msg())
	}
	committed = true
	if C.fsync(directory) != 0 {
		db.owner.diagnostics << 'could not sync database directory: ${os.last_error().msg()}'
	}
}

fn (mut db Database) write_local_package(mut pkg Package, description bool, files bool) ! {
	fd := db.open_local_entry(pkg)!
	defer { db.close_local_descriptor(fd) }
	if description {
		if pkg.origin == .local_db {
			pkg.load_description() or { return db.owner.fail(.db_write, err.msg()) }
		}
		db.write_local_record(fd, 'desc', pkg.local_description())!
	}
	if files {
		if pkg.origin == .local_db {
			pkg.load_files() or { return db.owner.fail(.db_write, err.msg()) }
		}
		db.write_local_record(fd, 'files', pkg.local_files())!
	}
}

fn (mut db Database) remove_local_package(pkg &Package) ! {
	name := local_entry_name(pkg) or { return db.owner.fail(.db_remove, err.msg()) }
	parent := db.open_local_directory()!
	defer { db.close_local_descriptor(parent) }
	fd := C.openat(parent, unsafe { &char(name.str) }, C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 { return db.owner.fail(.db_remove, os.last_error().msg()) }
	dir := C.fdopendir(fd)
	if dir == unsafe { nil } {
		problem := os.last_error()
		db.close_local_descriptor(fd)
		return db.owner.fail(.db_remove, problem.msg())
	}
	defer {
		if C.closedir(dir) != 0 {
			db.owner.diagnostics << 'could not close removed database entry: ${os.last_error().msg()}'
		}
	}
	mut failure := ''
	for {
		mut pointer := &char(unsafe { nil })
		status := C.v_alpm_storage_next(dir, &pointer)
		if status == 0 { break }
		if status < 0 {
			failure = os.last_error().msg()
			break
		}
		entry := unsafe { cstring_to_vstring(pointer) }
		if entry in ['.', '..'] { continue }
		if C.unlinkat(fd, unsafe { &char(entry.str) }, 0) != 0 { failure = os.last_error().msg() }
	}
	if C.unlinkat(parent, unsafe { &char(name.str) }, C.AT_REMOVEDIR) != 0 {
		failure = os.last_error().msg()
	}
	if failure != '' { return db.owner.fail(.db_remove, failure) }
}

pub fn (mut pkg Package) set_reason(reason InstallReason) ! {
	if voidptr(pkg) == unsafe { nil } { return AlpmError{ kind: .wrong_args } }
	if pkg.owner == unsafe { nil } { return AlpmError{ kind: .wrong_args } }
	pkg.owner.check()!
	if pkg.origin != .local_db || pkg.database == unsafe { nil } || voidptr(pkg.database) != voidptr(pkg.owner.local) || !pkg.database.registered {
		return pkg.owner.fail(.wrong_args, "package is not in this handle's local database")
	}
	pkg.load_description() or { return pkg.owner.fail(.db_write, err.msg()) }
	if pkg.reason == reason { return }
	mut candidate := Package{ ...pkg, reason: reason }
	pkg.database.write_local_package(mut candidate, true, false) or { return pkg.owner.fail(.db_write, err.msg()) }
	pkg.reason = reason
}
