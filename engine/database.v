// behavior referenced to pacman lib/libalpm/db.c and be_local.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os

pub struct Group {
pub:
	name string
pub mut:
	packages []&Package
}

struct GroupCandidates {
mut:
	groups []&Group
}

pub struct Database {
pub:
	name     string
	path     string
	is_local bool
pub mut:
	diagnostics []string
mut:
	owner            &Handle = unsafe { nil }
	siglevel         u32
	usage            u32 = 15
	servers          []string
	cache_servers    []string
	registered       bool = true
	validated        bool
	invalid          bool
	missing          bool
	loaded           bool
	package_revision u64
	packages         []&Package
	by_name          map[string]&Package
	groups_loaded    bool
	groups           []&Group
}

fn (mut db Database) require_registered() ! {
	if db.owner == unsafe { nil } { return AlpmError{ kind: .db_null } }
	db.owner.require_live()!
	if !db.registered { return db.owner.fail(.db_null, db.name) }
}

fn (mut db Database) check() ! {
	db.require_registered()!
	db.owner.check()!
}

fn (mut db Database) detach() {
	db.owner.log(.debug, "unregistering database '${db.name}'\n")
	if db.loaded {
		db.owner.log(.debug, "freeing package cache for repository '${db.name}'\n")
		if db.groups_loaded {
			db.owner.log(.debug, "freeing group cache for repository '${db.name}'\n")
		}
	}
	db.packages = []&Package{}
	db.by_name = map[string]&Package{}
	db.groups = []&Group{}
	db.loaded = false
	db.groups_loaded = false
	db.registered = false
}

pub fn (mut db Database) unregister() ! {
	db.check()!
	if db.owner.transaction_active { return db.owner.fail(.trans_not_null, '') }
	if db.is_local {
		db.owner.local = unsafe { nil }
	} else {
		for index, candidate in db.owner.sync_dbs {
			if voidptr(candidate) == voidptr(db) {
				db.owner.sync_dbs.delete(index)
				break
			}
		}
	}
	db.detach()
}

fn (mut db Database) validate_local() ! {
	directory := C.opendir(unsafe { &char(db.path.str) })
	if directory == unsafe { nil } {
		problem := os.last_error()
		if problem.code() != int(C.ENOENT) { return db.owner.fail(.db_open, problem.msg()) }
		if unsafe { C.mkdir(&char(db.path.str), 0o755) } != 0 {
			reason := os.last_error().msg()
			db.owner.log(.error, localized_message('could not create directory %s: %s\n', db.path, reason))
			return db.owner.fail(.db_create, reason)
		}
		// creation succeeds without reopening the version file under a restrictive umask.
		write_local_version(db.path) or { return db.owner.fail(.db_create, err.msg()) }
		return
	}
	defer {
		if C.closedir(directory) != 0 {
			db.owner.diagnostics << 'could not close local validation directory: ${os.last_error().msg()}'
		}
	}
	version_path := os.join_path(db.path, 'ALPM_DB_VERSION')
	stream := C.fopen(unsafe { &char(version_path.str) }, c'r')
	if stream != unsafe { nil } {
		version := read_and_close_local_version(stream) or { return db.owner.fail(.db_version, err.msg()) }
		if version != 9 {
			return db.owner.fail(.db_version, 'unsupported local database version: ${version}')
		}
		return
	}
	for {
		C.errno = 0
		entry := C.readdir(directory)
		if entry == unsafe { nil } {
			if C.errno != 0 { return db.owner.fail(.db_open, os.last_error().msg()) }
			break
		}
		name := unsafe { cstring_to_vstring(&entry.d_name[0]) }
		if name !in ['.', '..'] {
			return db.owner.fail(.db_version, 'missing local database version')
		}
	}
	write_local_version(db.path) or { return db.owner.fail(.db_version, err.msg()) }
}

pub fn (mut db Database) get_valid() !bool {
	db.check()!
	if db.invalid { return db.owner.fail(.db_invalid_sig, db.name) }
	if db.validated || db.missing { return true }
	if db.is_local {
		db.validate_local()!
	} else {
		if C.faccessat(C.AT_FDCWD, unsafe { &char(db.path.str) }, C.R_OK, C.AT_SYMLINK_NOFOLLOW) != 0 {
			problem := os.last_error()
			db.owner.log(.debug, '"${db.path}" is not readable: ${problem.msg()}\n')
			if problem.code() == int(C.ENOENT) {
				db.missing = true
				db.validated = true
				db.owner.retrieval_event(RetrievalEvent{ kind: .database_missing, database: db.name })
				return true
			}
		}
		level := db.effective_siglevel()!
		if level & 1024 != 0 {
			db.owner.verify_database(mut db.owner, db.path, db.name, level) or {
				db.invalid = true
				return db.owner.fail(.db_invalid_sig, err.msg())
			}
		}
	}
	db.validated = true
	return true
}

pub fn (mut db Database) effective_siglevel() !u32 {
	db.require_registered()!
	return if db.siglevel & sig_use_default != 0 {
		u32(db.owner.opts.integers[.default_siglevel])
	} else {
		db.siglevel
	}
}

pub fn (mut db Database) get_usage() !u32 {
	db.require_registered()!
	return db.usage
}

pub fn (mut db Database) set_usage(value u32) ! {
	db.require_registered()!
	db.usage = value
}

pub fn (mut db Database) get_servers(cached bool) ![]string {
	db.require_registered()!
	return if cached { db.cache_servers.clone() } else { db.servers.clone() }
}

pub fn (mut db Database) add_server(value string, cached bool) ! {
	db.check()!
	input := c_string_prefix(value)
	if input == '' { return db.owner.fail(.wrong_args, 'empty server URL') }
	item := if input.ends_with('/') { input[..input.len - 1] } else { input }
	if cached { db.cache_servers << item.clone() } else { db.servers << item.clone() }
}

pub fn (mut db Database) set_servers(values []string, cached bool) ! {
	db.require_registered()!
	if cached { db.cache_servers = []string{} } else { db.servers = []string{} }
	for value in values { db.add_server(value, cached)! }
}

pub fn (mut db Database) remove_server(value string, cached bool) !bool {
	db.check()!
	input := c_string_prefix(value)
	if input == '' { return db.owner.fail(.wrong_args, 'empty server URL') }
	item := if input.ends_with('/') { input[..input.len - 1] } else { input }
	mut values := if cached { db.cache_servers.clone() } else { db.servers.clone() }
	index := values.index(item)
	if index < 0 { return false }
	values.delete(index)
	if cached { db.cache_servers = values.clone() } else { db.servers = values.clone() }
	return true
}

pub fn (mut db Database) invalidate() ! {
	db.check()!
	db.packages = []&Package{}
	db.by_name = map[string]&Package{}
	db.groups = []&Group{}
	db.loaded = false
	db.groups_loaded = false
	db.validated = false
	db.invalid = false
	db.missing = false
}

pub fn (mut db Database) package_cache() ![]&Package {
	db.ensure_package_cache()!
	return db.packages.clone()
}

fn (mut db Database) ensure_package_cache() ! {
	db.check()!
	db.ensure_package_cache_preserving_error()!
}

// db.c's internal cache lookup does not perform CHECK_HANDLE or report a miss.
fn (mut db Database) ensure_package_cache_preserving_error() ! {
	db.require_registered()!
	if db.invalid { return db.owner.fail(.db_invalid, db.name) }
	if db.loaded { return }
	if !db.validated && !db.get_valid()! { return db.owner.fail(.db_invalid_sig, db.name) }
	db.owner.log(.debug, "loading package cache for repository '${db.name}'\n")
	if db.missing {
		db.owner.log(.debug, "failed to load package cache for repository '${db.name}'\n")
		return db.owner.fail(.db_not_found, db.name)
	}
	if db.is_local {
		mut data := populate_owned_local_database(db.path, db) or {
			db.owner.log(.debug, "failed to load package cache for repository '${db.name}'\n")
			return db.owner.fail(.db_open, err.msg())
		}
		db.packages = data.packages
		db.by_name = data.by_name.move()
		db.diagnostics << data.diagnostics
	} else {
		mut data := read_owned_sync_database(db.path, db.name, db) or {
			db.owner.log(.debug, "failed to load package cache for repository '${db.name}'\n")
			if err is SyncDatabaseLoadError {
				if err.invalidate {
					db.validated = false
					db.invalid = true
				}
				return db.owner.fail(err.kind, err.msg())
			}
			return db.owner.fail(.db_invalid, err.msg())
		}
		db.packages = data.packages
		db.by_name = data.by_name.move()
		db.diagnostics << data.diagnostics
	}
	db.loaded = true
	db.package_revision++
}

pub fn (mut db Database) get_pkg(name string) ?&Package {
	db.check() or { return none }
	pkgname := c_string_prefix(name)
	if pkgname == '' {
		db.owner.fail(.wrong_args, 'empty package name')
		return none
	}
	db.ensure_package_cache() or {
		// db.c exposes lookup failure as pkg_not_found even when cache loading fails.
		db.owner.fail(.pkg_not_found, err.msg())
		return none
	}
	if pkg := db.by_name[pkgname] { return pkg }
	db.owner.fail(.pkg_not_found, pkgname)
	return none
}

pub fn (mut db Database) group_cache() ![]&Group {
	db.ensure_group_cache()!
	return db.groups.clone()
}

fn (mut db Database) ensure_group_cache() ! {
	db.ensure_package_cache()!
	if db.groups_loaded { return }
	mut named := map[string]&GroupCandidates{}
	for mut pkg in db.packages {
		pkg.load_description() or { pkg.diagnostics << err.msg() }
		for name in pkg.groups {
			mut candidates := named[name] or {
				created := &GroupCandidates{}
				named[name] = created
				created
			}
			mut found := false
			for mut candidate in candidates.groups {
				// Each package is visited once. Any duplicate membership for
				// this package is therefore already at the end of the group.
				if voidptr(candidate.packages.last()) != voidptr(pkg) {
					candidate.packages << pkg
					found = true
					break
				}
			}
			if !found {
				created := &Group{ name: name, packages: [pkg] }
				candidates.groups << created
				db.groups << created
			}
		}
	}
	db.groups_loaded = true
}

pub fn (mut db Database) get_group(name string) ?&Group {
	db.check() or { return none }
	groupname := c_string_prefix(name)
	if groupname == '' {
		db.owner.fail(.wrong_args, 'empty group name')
		return none
	}
	db.ensure_group_cache() or { return none }
	for group in db.groups { if group.name == groupname { return group } }
	return none
}
