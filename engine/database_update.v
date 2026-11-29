// sync refresh status, events and cache lifetime follow pacman be_sync.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os

fn (mut handle Handle) lock_database() ! {
	if handle.lockfd >= 0 { return }
	make_directory_mode(os.dir(handle.lockfile), 0o755) or { return handle.fail(.handle_lock, err.msg()) }
	for {
		handle.lockfd = C.open(unsafe { &char(handle.lockfile.str) }, C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_CLOEXEC, 0)
		if handle.lockfd >= 0 { return }
		if C.errno != C.EINTR { return handle.fail(.handle_lock, os.last_error().msg()) }
	}
}

fn (mut handle Handle) sync_directory() !string {
	path := handle.dbpath + 'sync'
	if info := os.stat(path) {
		if info.mode & 0o170000 != 0o040000 {
			if C.unlink(unsafe { &char(path.str) }) != 0 {
				return handle.fail(.system, os.last_error().msg())
			}
		}
	}
	make_directory_mode(path, 0o755) or { return handle.fail(.system, err.msg()) }
	return path + '/'
}

pub fn (mut handle Handle) update_databases(databases []&Database, force bool) !bool {
	handle.begin_retrieval()!
	defer { handle.retrieval_active = false }
	if databases.len == 0 { return handle.fail(.wrong_args, 'no databases supplied') }
	directory := handle.sync_directory()!
	old_mask := C.umask(0o022)
	defer { C.umask(old_mask) }
	owned_before := handle.lockfd >= 0
	handle.lock_database()!
	defer {
		// a refresh may borrow a transaction's lock, but must never release it.
		if !owned_before {
			kind := handle.last_error
			detail := handle.last_detail
			valid := handle.last_detail_valid
			if handle.unlock_async() < 0 {
				handle.diagnostics << 'could not remove lock file ${handle.lockfile}: ${os.last_error().msg()}'
			}
			handle.last_error = kind
			handle.last_detail = detail
			handle.last_detail_valid = valid
		}
	}
	mut requests := []DownloadRequest{}
	mut selected := []&Database{}
	mut seen := map[string]bool{}
	for db in databases {
		if db == unsafe { nil } || voidptr(db.owner) != voidptr(handle) {
			return handle.fail(.wrong_args, 'database belongs to another handle')
		}
		if !db.registered { return handle.fail(.db_null, db.name) }
		if db.usage & 1 == 0 { continue }
		if db.is_local { return handle.fail(.wrong_args, 'cannot refresh a local database') }
		if db.servers.len == 0 { return handle.fail(.server_none, db.name) }
		if seen[db.name] { continue }
		seen[db.name] = true
		level := db.effective_siglevel()!
		filename := db.name + handle.opts.strings[.db_extension]
		requests << DownloadRequest{
			filename:           filename
			filepath:           filename
			servers:            db.servers.clone()
			force:              force || db.invalid
			unlink_on_fail:     true
			download_signature: level & 1024 != 0
			signature_optional: level & 2048 != 0
			max_size:           128 * 1024 * 1024
		}
		selected << db
	}
	// pacman returns zero here even though no transfer was necessary.
	if requests.len == 0 {
		handle.check()!
		return true
	}
	handle.retrieval_event(RetrievalEvent{ kind: .db_retrieve_start })
	report := handle.download_files(requests, directory) or {
		handle.retrieval_event(RetrievalEvent{ kind: .db_retrieve_failed })
		return handle.fail(unsafe { Errno(err.code()) }, err.msg())
	}
	handle.retrieval_event(RetrievalEvent{ kind: .db_retrieve_done })
	mut problem := ''
	mut kind := Errno.ok
	for mut db in selected {
		db.invalidate()!
		db.get_valid() or {
			problem = err.msg()
			kind = unsafe { Errno(err.code()) }
		}
	}
	if kind != .ok { return handle.fail(kind, problem) }
	handle.check()!
	return report.updated
}
