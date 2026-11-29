// behavior referenced to pacman lib/libalpm/be_package.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os

// this is the raw archive loader; signature/trust policy belongs to the handle.
pub fn read_package_archive(path string, full bool) !Package {
	info := os.stat(path)!
	mut reader := open_archive(path)!
	result := parse_package_archive(mut reader, path, i64(info.size), full, unsafe { nil }) or {
		return reader.close_error(err)
	}
	reader.close()!
	return result
}

fn (mut pkg Package) simple_archive_path(path string) bool {
	if path in ['.INSTALL', '.NSPKG-HOOK'] {
		pkg.scriptlet = true
		return true
	}
	return path.starts_with('.')
}

struct PackageArchiveError {
	kind    Errno
	message string
}

fn (problem PackageArchiveError) msg() string { return problem.message }

fn (problem PackageArchiveError) code() int { return int(problem.kind) }

fn parse_package_archive(mut reader ArchiveReader, path string, size i64, full bool, owner &Handle) !Package {
	mut pkg := Package{ filename: path, has_filename: true, size: size, origin: .file, validation: 1, owner: unsafe { owner } }
	pkg.diagnostics << reader.warnings
	pkg.local_metadata_log(.debug, 'starting package load for ${path}\n')
	mut config := false
	mut hit_mtree := false
	for {
		entry := reader.next_record() or {
			pkg.local_metadata_log(.error, localized_message('error while reading package %s: %s\n', path, reader.archive_detail()))
			return PackageArchiveError{ kind: .libarchive, message: err.msg() }
		}
		if entry.eof { break }
		if entry.name == '.PKGINFO' {
			pkg.parse_archive_pkginfo(mut reader) or {
				pkg.local_metadata_log(.error, localized_message('could not parse package description file in %s\n', path))
				return PackageArchiveError{ kind: .pkg_invalid, message: err.msg() }
			}
			if pkg.name == '' {
				pkg.local_metadata_log(.error, localized_message('missing package name in %s\n', path))
				return PackageArchiveError{ kind: .pkg_invalid, message: 'missing package name' }
			}
			if pkg.version == '' {
				pkg.local_metadata_log(.error, localized_message('missing package version in %s\n', path))
				return PackageArchiveError{ kind: .pkg_invalid, message: 'missing package version' }
			}
			if !pkg.version.contains('-') {
				pkg.local_metadata_log(.error, localized_message('invalid package version in %s\n', path))
				return PackageArchiveError{ kind: .pkg_invalid, message: 'invalid package version' }
			}
			config = true
			continue
		} else if full && entry.name == '.MTREE' {
			pkg.local_metadata_log(.debug, 'found mtree for package ${path}, getting file list\n')
			pkg.load_mtree_files(mut reader) or {
				pkg.diagnostics << 'invalid mtree; scanning archive entries: ${err}'
				if owner != unsafe { nil } {
					mut current := unsafe { owner }
					current.fail(.libarchive, err.msg())
				}
				hit_mtree = false
				continue
			}
			hit_mtree = true
			continue
		} else if pkg.simple_archive_path(entry.name) {
			continue
		} else if full && !hit_mtree {
			pkg.files << package_file(entry.name, entry.size, entry.mode)
		}
		reader.skip_data() or {
			pkg.local_metadata_log(.error, localized_message('error while reading package %s: %s\n', path, reader.archive_detail()))
			return PackageArchiveError{ kind: .libarchive, message: err.msg() }
		}
		if (!full || hit_mtree) && config { break }
	}
	if !config {
		pkg.local_metadata_log(.error, localized_message('missing package metadata in %s\n', path))
		return PackageArchiveError{ kind: .pkg_invalid, message: 'missing .PKGINFO in ${path}' }
	}
	if full && pkg.files.len > 0 {
		pkg.local_metadata_log(.debug, 'sorting package filelist for ${path}\n')
	}
	problems := pkg.metadata_problems()
	if problems.len > 0 {
		log_local_package_metadata(&pkg)
		return PackageArchiveError{ kind: .pkg_invalid, message: problems.join('; ') }
	}
	pkg.desc_loaded = true
	pkg.scriptlet_loaded = true
	pkg.files_loaded = full
	if full { pkg.files.sort(a.name < b.name) }
	return pkg
}

pub struct ArchiveMember {
pub:
	found bool
	data  []u8
}

pub fn read_archive_member(path string, member string) !ArchiveMember {
	mut reader := open_archive(path)!
	result := find_archive_member(mut reader, member) or { return reader.close_error(err) }
	reader.close()!
	return result
}

fn find_archive_member(mut reader ArchiveReader, member string) !ArchiveMember {
	for {
		entry := reader.next_record()!
		if entry.eof { return ArchiveMember{} }
		if entry.name == member {
			return ArchiveMember{ found: true, data: reader.read_all(false)! }
		}
		reader.skip_data()!
	}
	return ArchiveMember{}
}

pub fn (pkg &Package) read_changelog() !ArchiveMember {
	if pkg.origin == .file { return read_archive_member(pkg.filename, '.CHANGELOG') }
	if pkg.origin != .local_db { return error('changelog is unavailable for sync packages') }
	path := os.join_path(pkg.local_path, 'changelog')
	if !os.exists(path) { return ArchiveMember{} }
	return ArchiveMember{ found: true, data: os.read_bytes(path)! }
}

pub struct PackageMtree {
pub:
	found   bool
	entries []MtreeRecord
}

pub fn (pkg &Package) read_package_mtree() !PackageMtree {
	if pkg.origin != .local_db { return error('mtree queries require an installed package') }
	path := os.join_path(pkg.local_path, 'mtree')
	if !os.exists(path) { return PackageMtree{} }
	return PackageMtree{ found: true, entries: read_mtree(os.read_bytes(path)!)! }
}
