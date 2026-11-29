// removal policy follows pacman remove.c; ordering/state follow trans.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

pub enum PreparationEventKind {
	check_dependencies_start
	check_dependencies_done
	resolve_dependencies_start
	resolve_dependencies_done
	conflicts_start
	conflicts_done
	optional_dependency_removed
}

pub struct PreparationEvent {
pub:
	kind       PreparationEventKind
	package    &Package = unsafe { nil }
	dependency Dependency
}

pub type PreparationCallback = fn (voidptr, PreparationEvent)

pub fn (mut handle Handle) set_preparation_callback(callback PreparationCallback, context voidptr) ! {
	handle.check()!
	handle.preparation_callback = callback
	handle.preparation_context = context
}

fn (handle &Handle) preparation_event(event PreparationEvent) {
	if voidptr(handle.preparation_callback) != unsafe { nil } {
		handle.preparation_callback(handle.preparation_context, event)
	}
}

pub struct PreparationResult {
pub:
	success               bool
	kind                  Errno
	missing               []MissingDependency
	conflicts             []PackageConflict
	invalid_architectures []string
}

pub fn (mut handle Handle) prepare_transaction() !PreparationResult {
	mut trans := handle.current_transaction()!
	if trans.state != .initialized { return handle.fail(.trans_not_initialized, '') }
	// pacman leaves an empty transaction initialized rather than prepared.
	if trans.remove.len == 0 && trans.add.len == 0 { return PreparationResult{ success: true } }
	mut invalid_architectures := []string{}
	architectures := handle.opts.lists[.architectures]
	if architectures.len > 0 {
		for pkg in trans.add {
			dependency_metadata(pkg)
			if (!pkg.has_architecture && pkg.architecture == '') || pkg.architecture == 'any' {
				continue
			}
			if pkg.architecture !in architectures {
				invalid_architectures << '${pkg.name}-${pkg.version}-${pkg.architecture}'
			}
		}
	}
	if invalid_architectures.len > 0 {
		handle.fail(.pkg_invalid_arch, '')
		return PreparationResult{ kind: .pkg_invalid_arch, invalid_architectures: invalid_architectures }
	}
	mut local := handle.local_database()!
	installed := local.package_cache()!
	result := if trans.add.len > 0 {
		handle.prepare_install(mut trans, installed)!
	} else {
		handle.prepare_removal(mut trans, installed)!
	}
	if !result.success { return result }
	if !trans.flags.has(.no_deps) {
		trans.add = order_dependencies(trans.add, installed, trans.remove, false).packages
		trans.remove = order_dependencies(trans.remove, installed, [], true).packages
	}
	trans.state = .prepared
	return PreparationResult{ success: true }
}

fn (mut handle Handle) prepare_removal(mut trans Transaction, installed []&Package) !PreparationResult {
	if trans.flags.has(.recurse) && !trans.flags.has(.cascade) {
		trans.remove = snapshot_removal_closure(installed, trans.remove, trans.flags.has(.recurse_all))
	}
	if !trans.flags.has(.no_deps) {
		handle.preparation_event(PreparationEvent{ kind: .check_dependencies_start })
		handle.log(.debug, 'looking for unsatisfied dependencies\n')
		handle.check()!
		mut missing := check_dependencies(installed, trans.remove, [], DependencyCheckOptions{
			reverse:         true
			ignore_versions: trans.flags.has(.no_depversion)
			assumed:         handle.opts.assumed
		})
		for missing.len > 0 {
			if trans.flags.has(.cascade) {
				for miss in missing {
					if _ := find_package(trans.remove, miss.target) { continue }
					pkg := find_package(installed, miss.target) or {
						handle.log(.error, localized_message('could not find %s in database -- skipping\n', miss.target))
						continue
					}
					handle.log(.debug, 'pulling ${pkg.name} in target list\n')
					trans.remove << package_snapshot(pkg)
				}
			} else if trans.flags.has(.unneeded) {
				for miss in missing {
					for index, pkg in trans.remove {
						if pkg.name == miss.causing_package {
							trans.remove.delete(index)
							handle.log(.warning, localized_message('removing %s from target list\n', pkg.name))
							break
						}
					}
				}
			} else {
				handle.fail(.unsatisfied_deps, '')
				return PreparationResult{ kind: .unsatisfied_deps, missing: missing }
			}
			handle.check()!
			missing = check_dependencies(installed, trans.remove, [], DependencyCheckOptions{
				reverse:         true
				ignore_versions: trans.flags.has(.no_depversion)
				assumed:         handle.opts.assumed
			})
		}
	}
	if trans.flags.has(.cascade) && trans.flags.has(.recurse) {
		trans.remove = snapshot_removal_closure(installed, trans.remove, trans.flags.has(.recurse_all))
	}
	if !trans.flags.has(.no_deps) {
		for pkg in installed {
			// remove.c reads optdepends even for packages elected for removal.
			handle.check()!
			dependency_metadata(pkg)
			if _ := find_package(trans.remove, pkg.name) { continue }
			for optional in pkg.optdepends {
				if _ := find_satisfier(trans.remove, optional) {
					handle.preparation_event(PreparationEvent{ kind: .optional_dependency_removed, package: pkg, dependency: optional })
				}
			}
		}
		handle.preparation_event(PreparationEvent{ kind: .check_dependencies_done })
	}
	return PreparationResult{ success: true }
}

fn snapshot_removal_closure(installed []&Package, targets []&Package, include_explicit bool) []&Package {
	selected := recursive_removals(installed, targets, include_explicit)
	mut result := targets.clone()
	for index in targets.len .. selected.len { result << package_snapshot(selected[index]) }
	return result
}
