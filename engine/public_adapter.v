// the public facade uses these guards for methods without a core operation.
module engine

pub fn (mut handle Handle) validate_handle() ! {
	handle.check()!
}

pub fn (mut handle Handle) validate_handle_preserving_error() ! {
	handle.require_live()!
}

// sync.c's public getter returns the stored field even when computation fails.
// transaction preparation still uses the error-returning computation directly.
pub fn (mut handle Handle) package_download_size_value(mut pkg Package) !i64 {
	handle.require_live()!
	return handle.package_download_size(mut pkg) or { pkg.download_bytes }
}

pub fn (mut handle Handle) set_error(kind Errno, detail string) IError {
	return handle.fail(kind, detail)
}

pub fn (mut db Database) validate_database() ! {
	db.check()!
}

// db.c metadata accessors do not use CHECK_HANDLE or clear pm_errno.
pub fn (mut db Database) validate_database_preserving_error() ! {
	db.require_registered()!
}

// Borrowed facade lists can be reused until cache membership or order changes.
pub fn (mut db Database) package_cache_revision() !u64 {
	db.ensure_package_cache()!
	return db.package_revision
}

// Searching a successfully loaded cache leaves errno clear even on a miss.
pub fn (mut db Database) find_cached_package(name string) ?&Package {
	db.ensure_package_cache() or { return none }
	return db.by_name[c_string_prefix(name)] or { return none }
}
