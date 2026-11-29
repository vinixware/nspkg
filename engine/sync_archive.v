// db.c/be_sync.c distinguish open, parse and header failures when caching validity.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

struct SyncDatabaseLoadError {
	kind       Errno
	invalidate bool
	message    string
}

fn (problem SyncDatabaseLoadError) msg() string { return problem.message }

fn (problem SyncDatabaseLoadError) code() int { return int(problem.kind) }

fn (mut reader ArchiveReader) close_sync_error(kind Errno, invalidate bool, problem IError) IError {
	mut detail := problem.msg()
	reader.close() or { detail += '; ' + err.msg() }
	return SyncDatabaseLoadError{ kind: kind, invalidate: invalidate, message: detail }
}

fn open_sync_archive(path string, owner &Handle) !ArchiveReader {
	return open_handle_archive(path, owner, .db_open) or {
		kind := if err is ArchiveOpenError { err.kind } else { Errno.db_open }
		return SyncDatabaseLoadError{ kind: kind, invalidate: true, message: err.msg() }
	}
}

fn read_owned_sync_database(path string, name string, source &Database) !SyncDatabase {
	mut reader := open_sync_archive(path, source.owner)!
	result := parse_sync_database(mut reader, path, name, source) or {
		if err is SyncDatabaseLoadError {
			return reader.close_sync_error(err.kind, err.invalidate, err)
		}
		return reader.close_sync_error(.db_invalid, true, err)
	}
	reader.close() or { return SyncDatabaseLoadError{ kind: .libarchive, message: err.msg() } }
	return result
}
