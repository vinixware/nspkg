// behavior referenced to pacman lib/libalpm/package.c and sync.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

fn collect_reverse_dependencies(pkg &Package, packages []&Package, optional bool, mut result []string, mut seen map[string]bool) {
	dependency_metadata(pkg)
	for candidate in packages {
		dependency_metadata(candidate)
		dependencies := if optional { candidate.optdepends } else { candidate.depends }
		if candidate.name !in seen && dependencies.any(pkg.satisfies(it)) {
			result << candidate.name
			seen[candidate.name] = true
		}
	}
}

pub fn (mut handle Handle) reverse_dependencies(pkg &Package, optional bool) ![]string {
	handle.check()!
	mut result := []string{}
	mut seen := map[string]bool{}
	if pkg.origin == .sync_db {
		for mut db in handle.sync_dbs {
			collect_reverse_dependencies(pkg, db.package_cache()!, optional, mut result, mut seen)
		}
		result.sort()
	} else {
		mut db := if pkg.origin == .local_db {
			pkg.owner_database()!
		} else {
			handle.local_database()!
		}
		collect_reverse_dependencies(pkg, db.package_cache()!, optional, mut result, mut seen)
	}
	return result
}

pub fn (mut handle Handle) find_group_packages(databases []&Database, name string, needed bool) ![]&Package {
	return handle.group_packages(databases, name, needed, false)
}

pub fn (mut handle Handle) find_group_packages_for_transaction(databases []&Database, name string) ![]&Package {
	return handle.group_packages(databases, name, false, true)
}

fn (mut handle Handle) group_packages(databases []&Database, name string, forced_needed bool, from_transactions bool) ![]&Package {
	handle.check()!
	mut result := []&Package{}
	mut ignored := map[string]bool{}
	mut selected := map[string]bool{}
	for pointer in databases {
		mut db := unsafe { pointer }
		group := db.get_group(name) or { continue }
		mut owner := unsafe { db.owner }
		for pkg_pointer in group.packages {
			mut pkg := unsafe { pkg_pointer }
			if pkg.name in ignored { continue }
			needed := if from_transactions {
				owner.transaction_active && owner.transaction.flags.has(.needed)
			} else {
				forced_needed
			}
			if needed {
				mut local := owner.local_database()!
				if installed := local.get_pkg(pkg.name) {
					if pkg_vercmp(pkg.version, installed.version) == 0 {
						owner.log(.warning, localized_message('%s-%s is up to date -- skipping\n', installed.name, installed.version))
						ignored[pkg.name] = true
						continue
					}
				}
			}
			if owner.should_ignore(mut pkg)! {
				ignored[pkg.name] = true
				questions := owner.dependency_questions
				if voidptr(questions.install_ignored) == unsafe { nil }
					|| !questions.install_ignored(questions.context, pkg) {
					continue
				}
			}
			if pkg.name in selected { continue }
			result << pkg
			selected[pkg.name] = true
		}
	}
	return result
}
