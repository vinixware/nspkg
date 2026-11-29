// dependency expansion and conflict policy follow pacman lib/libalpm/sync.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

fn remove_named(mut packages []&Package, name string) {
	for index, pkg in packages {
		if pkg.name == name {
			packages.delete(index)
			return
		}
	}
}

fn (mut handle Handle) prepare_install(mut trans Transaction, installed []&Package) !PreparationResult {
	from_sync := trans.add.any(it.origin == .sync_db)
	for mut db in handle.sync_dbs {
		if db.invalid { return handle.fail(.db_invalid, db.name) }
		if !db.validated { db.get_valid()! }
		if from_sync && db.missing { return handle.fail(.db_not_found, db.name) }
	}
	if !trans.flags.has(.no_deps) {
		handle.preparation_event(PreparationEvent{ kind: .resolve_dependencies_start })
		mut remove := trans.remove.clone()
		for pkg in trans.add { remove << pkg.removes }
		excluded := dependency_index(trans.add, [], false)
		fake_local := installed.filter(!excluded.has_name(it.name))
		mut resolved := []&Package{}
		mut unresolvable := []&Package{}
		mut missing := []MissingDependency{}
		for pkg in trans.add {
			resolution := handle.resolve_dependencies_into(fake_local, pkg, trans.add, mut resolved, remove, trans.flags.has(.no_depversion))!
			if !resolution.success {
				unresolvable << pkg
				missing << resolution.missing
			}
		}
		if unresolvable.len > 0 {
			questions := handle.dependency_questions
			if voidptr(questions.skip_unresolvable) == unsafe { nil }
				|| !questions.skip_unresolvable(questions.context, unresolvable.clone()) {
				handle.fail(.unsatisfied_deps, '')
				return PreparationResult{ kind: .unsatisfied_deps, missing: missing }
			}
			handle.last_error = .ok
			handle.last_detail_valid = false
		}
		mut filenames := map[string]bool{}
		for pkg in resolved {
			// the size check reports missing filenames; comparing null ones crashes C.
			if pkg.filename == '' && !pkg.has_filename {
				continue
			}
			if pkg.filename in filenames { return handle.fail(.trans_dup_filename, pkg.filename) }
			filenames[pkg.filename] = true
		}
		target_names := dependency_index(trans.add, [], false)
		for pointer in resolved {
			if target_names.has_name(pointer.name) { continue }
			mut pkg := unsafe { pointer }
			pkg.reason = .depend
		}
		trans.unresolvable = unresolvable
		trans.add = resolved
		handle.preparation_event(PreparationEvent{ kind: .resolve_dependencies_done })
	}
	if !trans.flags.has(.no_conflicts) {
		handle.preparation_event(PreparationEvent{ kind: .conflicts_start })
		for conflict in find_conflicts(trans.add) {
			first := find_package(trans.add, conflict.package1.name) or { continue }
			second := find_package(trans.add, conflict.package2.name) or { continue }
			removed := if first.satisfies(dep_from_string(second.name)) {
				second
			} else if second.satisfies(dep_from_string(first.name)) {
				first
			} else {
				handle.log(.error, localized_message('unresolvable package conflicts detected\n'))
				handle.fail(.conflicting_deps, '')
				return PreparationResult{ kind: .conflicting_deps, conflicts: [conflict] }
			}
			kept := if voidptr(removed) == voidptr(first) { second } else { first }
			handle.log(.warning, localized_message("removing '%s-%s' from target list because it conflicts with '%s-%s'\n", removed.name, removed.version, kept.name, kept.version))
			remove_named(mut trans.add, removed.name)
			trans.unresolvable << removed
		}
		for conflict in find_outer_conflicts(installed, trans.add) {
			victim := conflict.package2.name
			if _ := find_package(trans.remove, victim) { continue }
			if trans.add.any(find_package(it.removes, victim) != none) { continue }
			questions := handle.dependency_questions
			if voidptr(questions.remove_conflict) == unsafe { nil }
				|| !questions.remove_conflict(questions.context, conflict) {
				handle.log(.error, localized_message('unresolvable package conflicts detected\n'))
				handle.fail(.conflicting_deps, '')
				return PreparationResult{ kind: .conflicting_deps, conflicts: [conflict] }
			}
			mut pkg := find_package(trans.add, conflict.package1.name) or {
				return handle.fail(.pkg_not_found, conflict.package1.name)
			}
			pkg.removes << conflict.package2
		}
		handle.preparation_event(PreparationEvent{ kind: .conflicts_done })
	}
	for pkg in trans.add {
		for victim in pkg.removes {
			if _ := find_package(trans.remove, victim.name) { continue }
			trans.remove << package_snapshot(victim)
		}
	}
	if !trans.flags.has(.no_deps) {
		missing := check_dependencies(installed, trans.remove, trans.add, DependencyCheckOptions{
			reverse:         true
			ignore_versions: trans.flags.has(.no_depversion)
			assumed:         handle.opts.assumed
		})
		if missing.len > 0 {
			handle.fail(.unsatisfied_deps, '')
			return PreparationResult{ kind: .unsatisfied_deps, missing: missing }
		}
	}
	for mut pkg in trans.add {
		mut local := handle.local
		old := local.get_pkg(pkg.name)
		handle.compute_download_size(mut pkg)!
		if installed_pkg := old {
			pkg.old_package = package_snapshot(installed_pkg)
			if installed_pkg.load_error != '' {
				return handle.fail(.pkg_invalid, installed_pkg.load_error)
			}
		}
	}
	return PreparationResult{ success: true }
}
