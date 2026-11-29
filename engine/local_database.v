// behavior referenced to pacman lib/libalpm/be_local.c and util.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os

pub struct LocalDatabase {
pub:
	path string
pub mut:
	packages    []&Package
	diagnostics []string
mut:
	by_name map[string]&Package
}

pub fn split_package_entry(entry string) !(string, string) {
	slash := entry.index_u8(`/`)
	component := if slash < 0 { entry } else { unsafe { entry.substr_unsafe(0, slash) } }
	last := component.last_index_u8(`-`)
	if last <= 0 { return error('invalid package database entry: ${entry}') }
	previous := unsafe { component.substr_unsafe(0, last) }.last_index_u8(`-`)
	if previous <= 0 { return error('invalid package database entry: ${entry}') }
	return component[..previous], component[previous + 1..]
}

// this reader never creates or modifies a database; handle setup owns creation.
pub fn read_local_database(path string) !LocalDatabase {
	validate_local_version(path)!
	return populate_local_database(path)
}

fn populate_local_database(path string) !LocalDatabase {
	return populate_owned_local_database(path, unsafe { nil })
}

fn C.dirfd(&C.DIR) i32

fn local_population_log(source &Database, level LogLevel, message string) {
	if source != unsafe { nil } && source.owner != unsafe { nil } {
		source.owner.log(level, message)
	}
}

fn log_local_package_metadata(pkg &Package) {
	if !pkg.owner.has_log_callback() { return }
	if pkg.name == '' || pkg.version == '' {
		pkg.local_metadata_log(.error, localized_message('invalid package metadata (name or version missing)'))
		return
	}
	if pkg.name[0] in [`.`, `-`] {
		pkg.local_metadata_log(.error, localized_message("invalid metadata for package %s-%s (package name cannot start with '.' or '-')\n", pkg.name, pkg.version))
	}
	// preserve package.c's argument order for diagnostics; native validity stays separate.
	if C.fnmatch(unsafe { &char(pkg.name.str) }, c'[![:alnum:]+_.@-]', 0) == 0 {
		pkg.local_metadata_log(.error, localized_message('invalid metadata for package %s-%s (package name contains invalid characters)\n', pkg.name, pkg.version))
	}
	if pkg.version.count('-') > 1 || pkg.version.contains('/') {
		pkg.local_metadata_log(.error, localized_message('invalid metadata for package %s-%s (package version contains invalid characters)\n', pkg.name, pkg.version))
	}
	if pkg.name.len + pkg.version.len + 1 > int(C.NAME_MAX) {
		pkg.local_metadata_log(.error, localized_message('invalid metadata for package %s-%s (package name and version too long)\n', pkg.name, pkg.version))
	}
}

fn populate_owned_local_database(path string, source &Database) !LocalDatabase {
	directory := C.opendir(unsafe { &char(path.str) })
	if directory == unsafe { nil } { return os.last_error() }
	mut db := LocalDatabase{ path: path }
	defer {
		if C.closedir(directory) != 0 && source != unsafe { nil } {
			mut owner := unsafe { source.owner }
			owner.diagnostics << 'could not close local database directory: ${os.last_error().msg()}'
		}
	}
	mut info := C.stat{}
	if C.fstat(C.dirfd(directory), &info) != 0 { return os.last_error() }
	for {
		C.errno = 0
		record := C.readdir(directory)
		if record == unsafe { nil } {
			// never expose a partially read installed-package list as a complete cache.
			if C.errno != 0 { return os.last_error() }
			break
		}
		entry := unsafe { cstring_to_vstring(&record.d_name[0]) }
		if entry in ['.', '..'] { continue }
		if record.d_type != C.DT_UNKNOWN {
			if record.d_type != C.DT_DIR { continue }
		} else {
			// Most filesystems supply the type in readdir. Only stat unknown types,
			// without following links or resolving the database pathname again.
			mut entry_info := C.v_alpm_storage_info{}
			if C.v_alpm_storage_stat(C.dirfd(directory), unsafe { &char(entry.str) }, &entry_info) != 0
				|| entry_info.mode & 0o170000 != 0o040000 {
				continue
			}
		}
		dir := os.join_path(path, entry)
		name, package_version := split_package_entry(entry) or {
			db.diagnostics << err.msg()
			local_population_log(source, .error, localized_message("invalid name for database entry '%s'\n", entry))
			continue
		}
		if name in db.by_name {
			db.diagnostics << 'duplicated database entry: ${name}'
			local_population_log(source, .error, localized_message("duplicated database entry '%s'\n", name))
			continue
		}
		mut pkg := &Package{
			name:       name
			version:    package_version
			origin:     .local_db
			local_path: dir
			owner:      if source == unsafe { nil } { unsafe { nil } } else { source.owner }
			database:   unsafe { source }
		}
		if pkg.owner.has_log_callback() {
			pkg.owner.log(.function, 'loading package data for ${name} : level=0x1\n')
		}
		pkg.diagnostics << pkg.metadata_problems()
		log_local_package_metadata(pkg)
		if pkg.owner.has_log_callback() {
			pkg.owner.log(.function, "adding '${name}' to package cache for db 'local'\n")
		}
		db.packages << pkg
		db.by_name[name] = pkg
	}
	db.packages.sort(a.name < b.name)
	local_population_log(source, .debug, "added ${db.packages.len} packages to package cache for db 'local'\n")
	return db
}

pub fn (db &LocalDatabase) get_pkg(name string) ?&Package {
	return db.by_name[name] or { return none }
}

pub fn (mut pkg Package) load_description() ! {
	if pkg.desc_loaded { return }
	if pkg.load_error != '' { return error(pkg.load_error) }
	if pkg.origin != .local_db { return error('package is not a local database entry') }
	pkg.local_metadata_log(.function, 'loading package data for ${pkg.name} : level=0x2\n')
	mut input := pkg.local_metadata_file('desc') or {
		pkg.load_error = err.msg()
		return err
	}
	defer { input.close() or { pkg.diagnostics << 'could not close local metadata: ${err.msg()}' } }
	pkg.parse_local_description(mut input) or {
		pkg.load_error = err.msg()
		return err
	}
	pkg.desc_loaded = true
}

pub fn (mut pkg Package) load_files() ! {
	if pkg.files_loaded { return }
	if pkg.load_error != '' { return error(pkg.load_error) }
	if pkg.origin != .local_db { return error('package is not a local database entry') }
	pkg.local_metadata_log(.function, 'loading package data for ${pkg.name} : level=0x4\n')
	mut input := pkg.local_metadata_file('files') or {
		pkg.load_error = err.msg()
		return err
	}
	defer { input.close() or { pkg.diagnostics << 'could not close local metadata: ${err.msg()}' } }
	pkg.parse_local_file_records(mut input) or {
		pkg.load_error = err.msg()
		return err
	}
	pkg.files_loaded = true
}

pub fn (mut pkg Package) load_scriptlet() ! {
	if pkg.scriptlet_loaded { return }
	if pkg.load_error != '' { return error(pkg.load_error) }
	if pkg.origin != .local_db { return error('package is not a local database entry') }
	pkg.local_metadata_log(.function, 'loading package data for ${pkg.name} : level=0x8\n')
	pkg.scriptlet = os.exists(os.join_path(pkg.local_path, 'install'))
		|| os.exists(os.join_path(pkg.local_path, 'native_hook'))
	pkg.scriptlet_loaded = true
}
