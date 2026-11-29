// target intersection, filesystem ownership and transfer skips follow conflict.c/filelist.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

pub enum FileConflictKind {
	target = 1
	filesystem
}

pub struct FileConflict {
pub:
	target             string
	kind               FileConflictKind
	file               string
	conflicting_target string
}

pub struct FileConflictResult {
pub:
	success   bool
	conflicts []FileConflict
}

fn file_path_compare(first string, second string) int {
	// File and directory spellings of the same path intersect.
	difference := first.len - second.len
	if difference == 1 && first.ends_with('/') && first.starts_with(second) {
		return 0
	}
	if difference == -1 && second.ends_with('/') && second.starts_with(first) {
		return 0
	}
	return first.compare(second)
}

fn file_names_sorted(files []PackageFile) bool {
	for i in 1 .. files.len {
		if files[i].name < files[i - 1].name { return false }
	}
	return true
}

fn next_file_index(files []PackageFile, index int, other string) int {
	next := index + 1
	// Stay with the linear merge for interleaved lists, and skip long sorted runs.
	if files.len - next <= 8 { return next }
	probe := next + 8
	// A directory can also match its basename before punctuation intervenes in sort order.
	bound := if other.ends_with('/') { other.substr_unsafe(0, other.len - 1) } else { other }
	if files[probe].name >= bound { return next }
	if files.last().name < bound { return files.len }
	mut low := probe + 1
	mut high := files.len
	for low < high {
		middle := low + (high - low) / 2
		if files[middle].name < bound { low = middle + 1 } else { high = middle }
	}
	return low
}

fn (handle &Handle) target_file_conflicts(first &Package, second &Package, sorted bool, mut conflicts []FileConflict) {
	mut a := 0
	mut b := 0
	for a < first.files.len && b < second.files.len {
		path := first.files[a].name
		other := second.files[b].name
		cmp := file_path_compare(path, other)
		if cmp < 0 {
			a = if sorted { next_file_index(first.files, a, other) } else { a + 1 }
		} else if cmp > 0 {
			b = if sorted { next_file_index(second.files, b, path) } else { b + 1 }
		} else {
			if !path.ends_with('/') || !other.ends_with('/') {
				full := handle.root + path
				if !handle.can_overwrite_file(path, full) || !package_has_file(second, path) {
					conflicts << FileConflict{ target: first.name, kind: .target, file: full, conflicting_target: second.name }
				}
			}
			a++
			b++
		}
	}
}

fn package_has_file(pkg &Package, path string) bool {
	return pkg != unsafe { nil } && pkg.find_file(path) != none
}

fn (handle &Handle) can_overwrite_file(path string, rooted_path string) bool {
	patterns := handle.opts.lists[.overwrite_files]
	return match_stored_patterns(patterns, path) == 0 || match_stored_patterns(patterns, rooted_path) == 0
}

struct FileDirectoryIdentity {
	device u64
	inode  u64
}

fn (mut root RootFilesystem) directory_owned_by(path string, owners []&Package, ancestors []FileDirectoryIdentity) bool {
	mut parent := root.resolve(path, true) or { return false }
	defer { parent.close() }
	fd := C.openat(parent.fd, unsafe { &char(parent.name.str) }, root_directory_flags())
	if fd < 0 { return false }
	defer { root.owner.close_process_descriptor(fd) }
	mut directory_info := C.v_alpm_root_info{}
	if C.v_alpm_root_stat(fd, c'.', &directory_info) != 0 { return false }
	identity := FileDirectoryIdentity{ device: directory_info.device, inode: directory_info.inode }
	if identity in ancestors { return false }
	mut visited := ancestors.clone()
	visited << identity
	names := root.directory_names(fd, 0) or { return false }
	for name in names {
		mut info := C.v_alpm_root_info{}
		if C.v_alpm_root_stat(fd, unsafe { &char(name.str) }, &info) != 0 { return false }
		is_dir := info.mode & 0o170000 == 0o040000
		entry := path + name + if is_dir { '/' } else { '' }
		if !owners.any(package_has_file(it, entry)) { return false }
		if is_dir && !root.directory_owned_by(entry, owners, visited) { return false }
	}
	return true
}

fn (mut handle Handle) find_file_conflicts(mut root RootFilesystem, mut trans Transaction) ![]FileConflict {
	mut installed := handle.local.package_cache()!
	mut installed_by_name := map[string]&Package{}
	for pkg in installed {
		if pkg.name !in installed_by_name { installed_by_name[pkg.name] = pkg }
	}
	mut owners_loaded := false
	mut conflicts := []FileConflict{}
	// Callbacks can reorder public file arrays between package pairs.
	callbacks_can_edit := handle.has_log_callback() || voidptr(handle.commit_progress_callback) != unsafe { nil }
	mut sorted_targets := false
	for current, first in trans.add {
		handle.commit_progress_for(.file_conflicts, '', (current * 100) / trans.add.len, trans.add.len, current)
		if current + 1 < trans.add.len && (current == 0 || callbacks_can_edit) {
			sorted_targets = trans.add[current..].all(file_names_sorted(it.files))
		}
		for second in trans.add[current + 1..] {
			handle.target_file_conflicts(first, second, sorted_targets, mut conflicts)
		}
		old := installed_by_name[first.name] or { unsafe { nil } }
		if old != unsafe { nil } {
			mut previous := unsafe { old }
			previous.load_files() or { return handle.fail(.db_invalid, err.msg()) }
		}
		mut skip_directory := ''
		mut old_index := 0
		// Loading another installed package may run a log callback inside this loop.
		ordered_old := old != unsafe { nil } && !handle.has_log_callback() && file_names_sorted(old.files)
		for file in first.files {
			if ordered_old {
				// Walk unchanged runs together, including after inserts or removals.
				for old_index < old.files.len && old.files[old_index].name < file.name {
					old_index = next_file_index(old.files, old_index, file.name)
				}
				if old_index < old.files.len && old.files[old_index].name == file.name {
					old_index++
					continue
				}
			}
			// Duplicate or out-of-order input can refer to an earlier entry.
			if package_has_file(old, file.name) { continue }
			if skip_directory != '' && file.name.starts_with(skip_directory) { continue }
			skip_directory = ''
			status := root.stat(file.name, false) or { return handle.fail(.system, err.msg()) }
			if !status.present { continue }
			is_directory := file.name.ends_with('/')
			if is_directory && status.info.mode & 0o170000 == 0o040000 { continue }
			relative := if is_directory { file.name[..file.name.len - 1] } else { file.name }
			full := handle.root + relative
			mut resolved := is_directory && package_has_file(old, relative)
			if !resolved { resolved = trans.remove.any(package_has_file(it, relative)) }
			if !resolved {
				for second in trans.add {
					if voidptr(first) == voidptr(second) { continue }
					owner := installed_by_name[second.name] or { continue }
					if package_has_file(owner, relative) {
						trans.skip_remove << relative
						resolved = true
						break
					}
				}
			}
			if resolved && is_directory { skip_directory = file.name }
			if !resolved && !owners_loaded {
				for mut pkg in installed {
					pkg.load_files() or { return handle.fail(.db_invalid, err.msg()) }
				}
				owners_loaded = true
			}
			if !resolved && status.info.mode & 0o170000 == 0o040000 {
				directory := relative + '/'
				owners := installed.filter(package_has_file(it, directory))
				if owners.len > 0 && owners.all(it.name == first.name || find_package(trans.remove, it.name) != none) {
					resolved = root.directory_owned_by(directory, owners, [])
				}
			}
			if !resolved {
				if _ := package_backup(first, relative) {
					resolved = !installed.any(package_has_file(it, relative))
				}
			}
			if !resolved && status.info.mode & 0o170000 != 0o040000 {
				resolved = handle.can_overwrite_file(file.name, full)
			}
			if !resolved {
				mut owner_name := ''
				for owner in installed {
					if package_has_file(owner, relative) {
						owner_name = owner.name
						break
					}
				}
				conflicts << FileConflict{
					target:             first.name
					kind:               .filesystem
					file:               full
					conflicting_target: owner_name
				}
			}
		}
	}
	handle.commit_progress_for(.file_conflicts, '', 100, trans.add.len, trans.add.len)
	return conflicts
}

pub fn (mut handle Handle) check_file_conflicts() !FileConflictResult {
	mut trans := handle.current_transaction()!
	if trans.state !in [.prepared, .downloading] { return handle.fail(.trans_not_prepared, '') }
	if trans.loading_packages {
		return handle.fail(.trans_not_null, 'transaction archive loading is active')
	}
	if trans.checking_files { return handle.fail(.trans_not_null, 'file-conflict check is active') }
	trans.checking_files = true
	was_executing := handle.execution_active
	handle.execution_active = true
	defer {
		trans.checking_files = false
		handle.execution_active = was_executing
	}
	trans.file_conflicts.clear()
	if trans.flags.has(.db_only) || trans.add.len == 0 {
		return FileConflictResult{ success: true }
	}
	for pkg in trans.add {
		if pkg.origin != .file || !pkg.files_loaded {
			return handle.fail(.wrong_args, 'file-conflict checks require fully loaded package archives')
		}
		for file in pkg.files {
			validate_package_path(file.name) or { return handle.fail(.pkg_invalid, err.msg()) }
		}
	}
	mut root := handle.open_root_filesystem()!
	defer { root.close() }
	handle.commit_event(CommitEvent{ kind: .file_conflicts_start })
	trans.file_conflicts = handle.find_file_conflicts(mut root, mut trans)!
	if trans.file_conflicts.len > 0 {
		handle.fail(.file_conflicts, '')
		return FileConflictResult{ conflicts: trans.file_conflicts.clone() }
	}
	handle.commit_event(CommitEvent{ kind: .file_conflicts_done })
	return FileConflictResult{ success: true }
}

pub fn (mut handle Handle) transaction_file_conflicts() ![]FileConflict {
	trans := handle.current_transaction()!
	return trans.file_conflicts.clone()
}
