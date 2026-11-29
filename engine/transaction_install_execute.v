// package execution order, reasons and install timestamps follow add.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os
import strconv
import time

fn C.archive_filter_bytes(&C.Archive, int) i64

fn installation_timestamp(value ?string, fallback i64) i64 {
	text := value or { return fallback }
	trimmed := text.trim_left(' \t\r\n\u000b\u000c')
	if trimmed == '' { return fallback }
	start := if trimmed[0] in [`+`, `-`] { 1 } else { 0 }
	if start == trimmed.len || !trimmed[start..].bytes().all(it.is_digit()) { return fallback }
	number := strconv.parse_uint(trimmed[start..], 10, 64) or { return fallback }
	return i64(if trimmed[0] == `-` { u64(0) - number } else { number })
}

fn (mut handle Handle) complete_file_targets(mut trans Transaction) ! {
	for index, pkg in trans.add {
		if pkg.origin != .file || pkg.files_loaded { continue }
		mut full := handle.read_package_for_handle(pkg.filename, true)!
		if !transaction_package_matches(pkg, full) {
			return handle.fail(.pkg_invalid, 'archive metadata changed: ${pkg.name}')
		}
		full.reason = pkg.reason
		full.validation = pkg.validation
		full.old_package = pkg.old_package
		trans.add[index] = full
	}
}

fn (mut db Database) invalidate_group_cache() {
	db.groups_loaded = false
	db.groups = []&Group{}
}

fn (mut handle Handle) remove_installed_record(pkg &Package) ! {
	handle.local.remove_local_package(pkg) or {
		kind := handle.last_error
		detail := handle.last_detail
		handle.log(.error, localized_message('could not remove database entry %s-%s\n', pkg.name, pkg.version))
		// retain the database failure if the diagnostic callback invokes another API.
		return handle.fail(kind, detail)
	}
	handle.local.by_name.delete(pkg.name)
	for index, installed in handle.local.packages {
		if installed.name == pkg.name {
			handle.local.packages.delete(index)
			handle.local.package_revision++
			break
		}
	}
	handle.local.invalidate_group_cache()
}

fn (mut handle Handle) cache_installed_package(pkg &Package) !&Package {
	mut installed := package_snapshot(pkg)
	installed.origin = .local_db
	installed.database = handle.local
	installed.owner = handle
	installed.local_path = os.join_path(handle.local.path, local_entry_name(pkg)!)
	handle.local.by_name[pkg.name] = installed
	// Keep the cache ordered without sorting every installed package again.
	mut low := 0
	mut high := handle.local.packages.len
	for low < high {
		middle := low + (high - low) / 2
		if handle.local.packages[middle].name < installed.name {
			low = middle + 1
		} else {
			high = middle
		}
	}
	handle.local.packages.insert(low, installed)
	handle.local.package_revision++
	handle.local.invalidate_group_cache()
	return installed
}

fn installation_operation(oldpkg &Package, pkg &Package) (PackageOperation, CommitProgressKind) {
	if oldpkg == unsafe { nil } { return .install, .add }
	comparison := pkg_vercmp(pkg.version, oldpkg.version)
	if comparison < 0 { return .downgrade, .downgrade }
	if comparison == 0 { return .reinstall, .reinstall }
	return .upgrade, .upgrade
}

fn (mut handle Handle) execute_install_package(mut root RootFilesystem, mut trans Transaction, mut pkg Package, current int) ! {
	oldpkg := if pkg.name in handle.local.by_name {
		pkg.old_package
	} else {
		unsafe { nil }
	}
	operation, progress := installation_operation(oldpkg, pkg)
	if oldpkg != unsafe { nil } { pkg.reason = oldpkg.reason }
	handle.commit_event(CommitEvent{ kind: .package_install_start, operation: operation, old_package: oldpkg, new_package: unsafe { pkg } })
	old_version := if oldpkg != unsafe { nil } { ?string(oldpkg.version) } else { ?string(none) }
	// the source's scriptlet getter clears errno even when the phase is disabled.
	handle.check()!
	if !trans.flags.has(.no_scriptlet) && pkg.scriptlet {
		phase := if oldpkg == unsafe { nil } { 'pre_install' } else { 'pre_upgrade' }
		handle.run_package_scriptlet(mut root, pkg, phase, pkg.version, old_version) or { handle.diagnostics << '${phase} ${pkg.name}: ${err.msg()}' }
	}
	if trans.flags.has(.all_deps) {
		pkg.reason = .depend
	} else if trans.flags.has(.all_explicit) {
		pkg.reason = .explicit
	}
	if oldpkg != unsafe { nil } {
		if !trans.flags.has(.db_only) { handle.remove_package_files(mut root, oldpkg, pkg, 0, 0)! }
		handle.remove_installed_record(oldpkg)!
	}
	handle.local.prepare_local_package(pkg) or {
		handle.record_action('error: could not create database entry ${pkg.name}-${pkg.version}\n')
		return handle.fail(.db_write, err.msg())
	}
	mut recorded := false
	defer {
		if !recorded {
			handle.local.remove_local_package(pkg) or { handle.diagnostics << 'cannot discard incomplete database entry ${pkg.name}: ${err.msg()}' }
		}
	}
	mut reader := open_archive(pkg.filename) or { return handle.fail(.pkg_open, err.msg()) }
	defer { reader.close() or { handle.diagnostics << err.msg() } }
	if !trans.flags.has(.db_only) {
		handle.commit_progress_for(progress, pkg.name, 0, trans.add.len, current)
	}
	for {
		record := reader.next_record() or { return handle.fail(.libarchive, err.msg()) }
		if record.eof { break }
		if trans.flags.has(.db_only) {
			if record.name.starts_with('.') {
				handle.extract_database_record(mut root, mut reader, record, pkg) or {
					handle.record_install_extraction_problem(pkg, oldpkg)
					return err
				}
			} else {
				reader.skip_data()!
			}
		} else {
			position := C.archive_filter_bytes(reader.handle, -1)
			percent := if pkg.size > 0 { int(f64(position) / f64(pkg.size) * 100) } else { 0 }
			handle.commit_progress_for(progress, pkg.name, if percent > 100 { 100 } else { percent }, trans.add.len, current)
			handle.extract_install_record(mut root, mut reader, record, mut pkg, oldpkg) or {
				handle.record_install_extraction_problem(pkg, oldpkg)
				return err
			}
		}
	}
	reader.close() or { return handle.fail(.libarchive, err.msg()) }
	pkg.install_date = installation_timestamp(os.getenv_opt('SOURCE_DATE_EPOCH'), time.now().unix())
	handle.local.write_local_package(mut pkg, true, true) or {
		handle.log(.error, localized_message('could not update database entry %s-%s\n', pkg.name, pkg.version))
		handle.record_action('error: could not update database entry ${pkg.name}-${pkg.version}\n')
		return handle.fail(.db_write, err.msg())
	}
	recorded = true
	installed := handle.cache_installed_package(pkg)!
	handle.commit_progress_for(progress, pkg.name, 100, trans.add.len, current)
	match operation {
		.install { handle.record_action('installed ${pkg.name} (${pkg.version})\n') }
		.reinstall { handle.record_action('reinstalled ${pkg.name} (${pkg.version})\n') }
		.upgrade {
			handle.record_action('upgraded ${pkg.name} (${oldpkg.version} -> ${pkg.version})\n')
		}
		.downgrade {
			handle.record_action('downgraded ${pkg.name} (${oldpkg.version} -> ${pkg.version})\n')
		}
		.remove {}
	}
	handle.check()!
	if !trans.flags.has(.no_scriptlet) && pkg.scriptlet {
		phase := if oldpkg == unsafe { nil } { 'post_install' } else { 'post_upgrade' }
		handle.run_package_scriptlet(mut root, installed, phase, pkg.version, old_version) or { handle.diagnostics << '${phase} ${pkg.name}: ${err.msg()}' }
	}
	handle.commit_event(CommitEvent{ kind: .package_install_done, operation: operation, old_package: oldpkg, new_package: unsafe { pkg } })
}

fn (mut handle Handle) execute_install_packages(mut root RootFilesystem, mut trans Transaction) ! {
	mut completed := 0
	for index, pointer in trans.add {
		if trans.state == .interrupted { break }
		mut pkg := unsafe { pointer }
		handle.execute_install_package(mut root, mut trans, mut pkg, index + 1) or {
			trans.state = .interrupted
			return handle.fail(.trans_abort, '${pkg.name}: ${err.msg()}')
		}
		completed++
	}
	if completed == trans.add.len {
		handle.run_ldconfig(mut root) or { handle.diagnostics << 'ldconfig: ${err.msg()}' }
	}
}

fn (mut handle Handle) record_install_extraction_problem(pkg &Package, oldpkg &Package) {
	operation := if oldpkg == unsafe { nil } { 'installing' } else { 'upgrading' }
	text := 'problem occurred while ${operation} ${pkg.name}\n'
	message := if oldpkg == unsafe { nil } {
		'problem occurred while installing %s\n'
	} else {
		'problem occurred while upgrading %s\n'
	}
	handle.log(.error, localized_message(message, pkg.name))
	handle.record_action('error: ' + text)
}
