// behavior referenced to pacman lib/libalpm/be_sync.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

pub struct SyncDatabase {
pub:
	name string
	path string
pub mut:
	packages    []&Package
	diagnostics []string
mut:
	by_name map[string]&Package
}

pub fn read_sync_database(path string, name string) !SyncDatabase {
	mut reader := open_archive(path)!
	result := parse_sync_database(mut reader, path, name, unsafe { nil }) or {
		return reader.close_error(err)
	}
	reader.close()!
	return result
}

fn sync_database_log(source &Database, level LogLevel, message string) {
	if source != unsafe { nil } { source.owner.log(level, message) }
}

fn sync_database_invalid(mut db SyncDatabase, source &Database) IError {
	sync_database_log(source, .debug, "freeing package cache for repository '${db.name}'\n")
	return SyncDatabaseLoadError{ kind: .db_invalid, invalidate: true, message: 'invalid sync database ${db.name}' }
}

fn parse_sync_database(mut reader ArchiveReader, path string, name string, source &Database) !SyncDatabase {
	// scan completed packages in batches, bounding garbage while their cache grows.
	was_enabled := gc_is_enabled()
	if was_enabled { gc_disable() }
	defer {
		if was_enabled {
			gc_enable()
			gc_collect()
		}
	}
	mut db := SyncDatabase{ name: name, path: path }
	db.diagnostics << reader.warnings
	mut invalid := false
	mut since_collection := 0
	for {
		entry := reader.next_record() or {
			if invalid { return sync_database_invalid(mut db, source) }
			sync_database_log(source, .error, localized_message("could not read db '%s' (%s)\n", name, reader.archive_detail()))
			sync_database_log(source, .debug, "freeing package cache for repository '${name}'\n")
			return SyncDatabaseLoadError{ kind: .libarchive, message: err.msg() }
		}
		if entry.eof { break }
		if entry.mode & 0o170000 == 0o040000 { continue }
		load_sync_entry(mut reader, entry, mut db, source) or {
			db.diagnostics << err.msg()
			sync_database_log(source, .error, localized_message("could not parse package description file '%s' from db '%s'\n", entry.name, name))
			invalid = true
		}
		since_collection++
		if was_enabled && since_collection == 8192 {
			gc_enable()
			gc_collect()
			gc_disable()
			since_collection = 0
		}
	}
	if invalid { return sync_database_invalid(mut db, source) }
	for mut pkg in db.packages {
		if pkg.has_sha256sum { pkg.validation |= 4 }
		if pkg.has_base64_sig { pkg.validation |= 8 }
		if pkg.validation == 0 { pkg.validation = 1 }
	}
	db.packages.sort(a.name < b.name)
	sync_database_log(source, .debug, "added ${db.packages.len} packages to package cache for db '${name}'\n")
	return db
}

fn load_sync_entry(mut reader ArchiveReader, entry ArchiveRecord, mut db SyncDatabase, source &Database) ! {
	if source != unsafe { nil } && source.owner.has_log_callback() {
		source.owner.log(.function, 'loading package data from archive entry ${entry.name}\n')
	}
	package_name, package_version := split_package_entry(entry.name) or {
		sync_database_log(source, .error, localized_message("invalid name for database entry '%s'\n", entry.name))
		sync_database_log(source, .debug, 'entry ${entry.name} could not be loaded into ${db.name} sync database\n')
		return err
	}
	mut pkg := if existing := db.by_name[package_name] {
		existing
	} else {
		mut created := &Package{
			name:             package_name
			version:          package_version
			origin:           .sync_db
			desc_loaded:      true
			files_loaded:     true
			scriptlet_loaded: true
			owner:            if source == unsafe { nil } { unsafe { nil } } else { source.owner }
			database:         unsafe { source }
		}
		problems := created.metadata_problems()
		if problems.len > 0 {
			log_local_package_metadata(created)
			sync_database_log(source, .debug, 'entry ${entry.name} could not be loaded into ${db.name} sync database\n')
			return error(problems.join('; '))
		}
		if created.owner.has_log_callback() {
			created.owner.log(.function, "adding '${package_name}' to package cache for db '${db.name}'\n")
		}
		db.packages << created
		db.by_name[package_name] = created
		created
	}
	at := entry.name.last_index('/') or {
		db.diagnostics << 'unknown database file: ${entry.name}'
		sync_database_log(source, .warning, localized_message('unknown database file: %s\n', entry.name))
		return
	}
	filename := entry.name[at + 1..]
	if filename in ['desc', 'depends', 'files'] {
		pkg.parse_sync_description(mut reader) or {
			if !(err is SyncFilenameError) {
				sync_database_log(source, .debug, 'error parsing database file: ${filename}\n')
			}
			return err
		}
	} else {
		db.diagnostics << 'unknown database file: ${entry.name}'
		sync_database_log(source, .debug, 'unknown database file: ${filename}\n')
	}
}

pub fn (db &SyncDatabase) get_pkg(name string) ?&Package {
	return db.by_name[name] or { return none }
}
