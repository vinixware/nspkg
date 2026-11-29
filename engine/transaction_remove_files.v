// file order, directory retention and pacsave policy follow pacman remove.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os
import strconv

fn package_backup(pkg &Package, path string) ?PackageBackup {
	if pkg == unsafe { nil } { return none }
	for backup in pkg.backup { if backup.name == path { return backup } }
	return none
}

fn (handle &Handle) skip_removal(newpkg &Package, path string) bool {
	if match_stored_patterns(handle.opts.lists[.no_upgrade], path) == 0 || path in handle.transaction.skip_remove {
		return true
	}
	if newpkg != unsafe { nil } {
		if _ := package_backup(newpkg, path) { return newpkg.find_file(path) != none }
	}
	return false
}

fn (mut handle Handle) can_remove_path(mut root RootFilesystem, path string) ! {
	if path.ends_with('/') {
		status := root.stat(path, false)!
		if status.present && status.info.mode & 0o170000 == 0o040000 && root.is_mountpoint(path, status.info.device)! {
			return
		}
	}
	// util.c's _alpm_access checks the leaf inode with AT_SYMLINK_NOFOLLOW.
	mut resolved := root.resolve(path, false) or {
		if err.code() in [int(C.ENOENT), int(C.ENOTDIR)] { return }
		return handle.fail(.pkg_cant_remove, err.msg())
	}
	defer { resolved.close() }
	if C.faccessat(resolved.fd, unsafe { &char(resolved.name.str) }, C.W_OK, C.AT_SYMLINK_NOFOLLOW) != 0 {
		problem := os.last_error()
		if problem.code() !in [int(C.EACCES), int(C.ETXTBSY)] && C.faccessat(resolved.fd, unsafe { &char(resolved.name.str) }, C.F_OK, C.AT_SYMLINK_NOFOLLOW) == 0 {
			handle.log(.error, localized_message("cannot remove file '%s': %s\n", handle.root + path, problem.msg()))
			return handle.fail(.pkg_cant_remove, '${path}: ${problem.msg()}')
		}
	}
}

fn (mut root RootFilesystem) is_mountpoint(path string, device u64) !bool {
	mut parent := root.resolve(path, false)!
	defer { parent.close() }
	mut info := C.v_alpm_root_info{}
	if C.v_alpm_root_stat(parent.fd, c'.', &info) != 0 { return os.last_error() }
	return device != info.device
}

fn (mut handle Handle) shift_pacsave(mut root RootFilesystem, parent &RootPath, path string) ! {
	prefix := parent.name + '.pacsave.'
	mut rotations := []u64{}
	for name in root.directory_names(parent.fd, 0)! {
		if !name.starts_with(prefix) { continue }
		digits := name[prefix.len..]
		if digits == '' || !digits.bytes().all(it.is_digit()) { continue }
		value := strconv.parse_uint(digits, 10, 64) or { return error('pacsave rotation number overflow') }
		if value == ~u64(0) { return error('pacsave rotation number overflow') }
		// the source shifts canonical numbered names, leaving leading-zero aliases alone.
		if value > 0 && digits == value.str() { rotations << value }
	}
	rotations.sort(a > b)
	for value in rotations {
		from := prefix + value.str()
		to := prefix + (value + 1).str()
		if C.renameat(parent.fd, unsafe { &char(from.str) }, parent.fd, unsafe { &char(to.str) }) != 0 {
			return os.last_error()
		}
	}
	previous := parent.name + '.pacsave'
	previous_status := root.stat(path.trim_right('/') + '.pacsave', true) or {
		if err.code() != int(C.ELOOP) { return err }
		RootStatus{}
	}
	if previous_status.present {
		next := previous + '.1'
		if C.renameat(parent.fd, unsafe { &char(previous.str) }, parent.fd, unsafe { &char(next.str) }) != 0 {
			return os.last_error()
		}
	}
}

fn (mut handle Handle) unlink_package_file(mut root RootFilesystem, oldpkg &Package, newpkg &Package, file PackageFile, nosave bool) ! {
	mut parent := root.resolve(file.name, false) or {
		if err.code() in [int(C.ENOENT), int(C.ENOTDIR)] { return }
		return err
	}
	defer { parent.close() }
	status := parent.stat()!
	if !status.present { return }
	if status.info.mode & 0o170000 == 0o040000 {
		fd := C.openat(parent.fd, unsafe { &char(parent.name.str) }, root_directory_flags())
		if fd < 0 { return os.last_error() }
		defer {
			if C.close(fd) != 0 {
				handle.diagnostics << 'could not close removal directory: ${os.last_error().msg()}'
			}
		}
		contents := root.directory_names(fd, 1) or {
			handle.diagnostics << 'could not inspect removal directory ${file.name}: ${err.msg()}'
			return
		}
		if contents.len > 0 { return }
		if newpkg != unsafe { nil } && newpkg.find_file(file.name) != none { return }
		mut parent_info := C.v_alpm_root_info{}
		if C.v_alpm_root_stat(parent.fd, c'.', &parent_info) != 0 { return os.last_error() }
		if status.info.device != parent_info.device { return }
		for installed in handle.local.packages {
			if installed.name == oldpkg.name { continue }
			mut owner := unsafe { installed }
			owner.load_files() or { return err }
			if owner.find_file(file.name) != none { return }
		}
		if C.unlinkat(parent.fd, unsafe { &char(parent.name.str) }, C.AT_REMOVEDIR) != 0 {
			return os.last_error()
		}
		return
	}
	if !nosave {
		if backup := package_backup(oldpkg, file.name) {
			mut modified := !backup.has_hash && backup.hash == ''
			if !modified {
				mut digest := ''
				if status.info.mode & 0o170000 == 0o120000 {
					target := root.stat(file.name, true) or {
						if err.code() != int(C.ELOOP) { return err }
						RootStatus{}
					}
					if target.present { digest = root.md5sum(file.name)! }
				} else {
					digest = root.md5sum_at(&parent)!
				}
				if digest != '' {
					modified = digest != backup.hash
				}
			}
			if modified {
				handle.shift_pacsave(mut root, &parent, file.name)!
				backup_name := parent.name + '.pacsave'
				if C.renameat(parent.fd, unsafe { &char(parent.name.str) }, parent.fd, unsafe { &char(backup_name.str) }) != 0 {
					problem := os.last_error()
					text := 'could not rename ${handle.root + file.name} to ${handle.root + file.name}.pacsave (${problem.msg()})\n'
					handle.log(.error, localized_message('could not rename %s to %s (%s)\n', handle.root + file.name, handle.root + file.name + '.pacsave', problem.msg()))
					handle.record_action('error: ' + text)
					return problem
				}
				handle.commit_event(CommitEvent{ kind: .pacsave_created, old_package: unsafe { oldpkg }, file: handle.root + file.name.trim_right('/') })
				filename := handle.root + file.name.trim_right('/')
				handle.record_action('warning: ${filename} saved as ${filename}.pacsave\n')
				return
			}
		}
	}
	if C.unlinkat(parent.fd, unsafe { &char(parent.name.str) }, 0) != 0 {
		problem := os.last_error()
		text := 'cannot remove ${handle.root + file.name} (${problem.msg()})\n'
		handle.log(.error, localized_message('cannot remove %s (%s)\n', handle.root + file.name, problem.msg()))
		handle.record_action('error: ' + text)
		return problem
	}
}

fn (mut handle Handle) remove_package_files(mut root RootFilesystem, oldpkg &Package, newpkg &Package, current int, total int) ! {
	for file in oldpkg.files {
		if !handle.skip_removal(newpkg, file.name) { handle.can_remove_path(mut root, file.name)! }
	}
	if newpkg == unsafe { nil } { handle.commit_progress(oldpkg.name, 0, total, current) }
	mut failures := 0
	mut detail := ''
	for index := oldpkg.files.len - 1; index >= 0; index-- {
		file := oldpkg.files[index]
		if handle.skip_removal(newpkg, file.name) { continue }
		handle.unlink_package_file(mut root, oldpkg, newpkg, file, handle.transaction.flags.has(.no_save)) or {
			failures++
			detail = '${file.name}: ${err.msg()}'
			handle.diagnostics << detail
		}
		if newpkg == unsafe { nil } {
			handle.commit_progress(oldpkg.name, ((oldpkg.files.len - 1 - index) * 100) / oldpkg.files.len, total, current)
		}
	}
	if newpkg == unsafe { nil } { handle.commit_progress(oldpkg.name, 100, total, current) }
	if failures > 0 {
		return handle.fail(.pkg_cant_remove, '${failures} removal failures: ${detail}')
	}
}
