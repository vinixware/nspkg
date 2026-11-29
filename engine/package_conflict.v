// behavior referenced to pacman lib/libalpm/conflict.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

// the core borrows packages; the public facade owns snapshots of conflict data.
pub struct PackageConflict {
pub:
	package1 &Package
	package2 &Package
	reason   Dependency
}

fn record_conflict(pkg1 &Package, pkg2 &Package, conflict Dependency, mut result []PackageConflict, mut seen map[string]map[string]bool, reverse bool) {
	if pkg1.name == pkg2.name { return }
	dependency_metadata(pkg2)
	if !pkg2.satisfies(conflict) { return }
	a := if reverse { pkg2 } else { pkg1 }
	b := if reverse { pkg1 } else { pkg2 }
	if !seen[a.name][b.name] {
		seen[a.name][b.name] = true
		result << PackageConflict{ package1: a, package2: b, reason: conflict }
	}
}

fn collect_conflicts(first []&Package, second []&Package, mut result []PackageConflict, mut seen map[string]map[string]bool, reverse bool) {
	mut index := &DependencyIndex(unsafe { nil })
	mut queries := 0
	for pkg1 in first {
		dependency_metadata(pkg1)
		for conflict in pkg1.conflicts {
			if queries == 1 && second.len > 1 && first.all(it.desc_loaded) && second.all(it.desc_loaded) {
				index = dependency_index(second, [], true)
			}
			queries++
			if index == unsafe { nil } {
				for pkg2 in second {
					record_conflict(pkg1, pkg2, conflict, mut result, mut seen, reverse)
				}
			} else {
				for link := index.head(conflict.name()); link != 0; {
					entry := index.links[link - 1]
					record_conflict(pkg1, second[entry.position], conflict, mut result, mut seen, reverse)
					link = entry.next
				}
			}
		}
	}
}

pub fn find_conflicts(packages []&Package) []PackageConflict {
	mut result := []PackageConflict{}
	mut seen := map[string]map[string]bool{}
	collect_conflicts(packages, packages, mut result, mut seen, false)
	return result
}

pub fn find_outer_conflicts(installed []&Package, targets []&Package) []PackageConflict {
	target_names := dependency_index(targets, [], false)
	untouched := installed.filter(!target_names.has_name(it.name))
	mut result := []PackageConflict{}
	mut seen := map[string]map[string]bool{}
	collect_conflicts(targets, untouched, mut result, mut seen, false)
	collect_conflicts(untouched, targets, mut result, mut seen, true)
	return result
}
