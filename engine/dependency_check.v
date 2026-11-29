// behavior referenced to pacman lib/libalpm/deps.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import hash

pub struct MissingDependency {
pub:
	target          string
	dependency      Dependency
	causing_package string
}

pub struct DependencyCheckOptions {
pub:
	reverse         bool
	ignore_versions bool
	assumed         []Dependency
}

fn dependency_metadata(pointer &Package) {
	mut pkg := unsafe { pointer }
	pkg.load_description() or { pkg.diagnostics << err.msg() }
}

pub fn find_package(packages []&Package, name string) ?&Package {
	for pkg in packages {
		if pkg.name == name { return pkg }
	}
	return none
}

// The buckets borrow package positions. Name and version checks on the actual
// package resolve hash collisions. No package names or provision strings are
// copied, and all links live in one array in input order.
struct DependencyCandidate {
	position int
	next     int
}

struct DependencyIndex {
	first_packages  []&Package
	second_packages []&Package
mut:
	buckets []int
	links   []DependencyCandidate
}

fn (index &DependencyIndex) bucket(name string) int {
	return int(hash.sum64_string(name, 0) % u64(index.buckets.len))
}

fn (index &DependencyIndex) head(name string) int {
	return index.buckets[index.bucket(name)]
}

fn (mut index DependencyIndex) add_name(name string, position int) {
	bucket := index.bucket(name)
	index.links << DependencyCandidate{ position: position, next: index.buckets[bucket] }
	index.buckets[bucket] = index.links.len
}

fn (mut index DependencyIndex) add_packages(packages []&Package, offset int, with_provisions bool) {
	for i := packages.len - 1; i >= 0; i-- {
		pkg := packages[i]
		index.add_name(pkg.name, offset + i)
		if !with_provisions { continue }
		for provision in pkg.provides {
			index.add_name(provision.name(), offset + i)
		}
	}
}

fn dependency_index(first []&Package, second []&Package, with_provisions bool) &DependencyIndex {
	mut count := first.len + second.len
	if !with_provisions && count <= 1 {
		return &DependencyIndex{ first_packages: first, second_packages: second }
	}
	if with_provisions {
		for pkg in first { count += pkg.provides.len }
		for pkg in second { count += pkg.provides.len }
	}
	mut index := &DependencyIndex{
		first_packages:  first
		second_packages: second
		buckets:         []int{len: count + 1}
		links:           []DependencyCandidate{cap: count}
	}
	index.add_packages(second, first.len, with_provisions)
	index.add_packages(first, 0, with_provisions)
	return index
}

fn (index &DependencyIndex) package_at(position int) &Package {
	if position < index.first_packages.len { return index.first_packages[position] }
	return index.second_packages[position - index.first_packages.len]
}

fn (index &DependencyIndex) has_name(name string) bool {
	if index.buckets.len == 0 {
		return (index.first_packages.len > 0 && index.first_packages[0].name == name)
			|| (index.second_packages.len > 0 && index.second_packages[0].name == name)
	}
	for link := index.head(name); link != 0; {
		entry := index.links[link - 1]
		if index.package_at(entry.position).name == name { return true }
		link = entry.next
	}
	return false
}

fn package_satisfies_dependency(pkg &Package, dependency Dependency) bool {
	if pkg.name == dependency.name() && version_satisfies(pkg.version, dependency) { return true }
	if pkg.owner != unsafe { nil } {
		mut owner := pkg.owner
		owner.check() or { return false }
	}
	dependency_metadata(pkg)
	return pkg.provides.any(provision_satisfies(it, dependency))
}

fn find_satisfier_position(packages []&Package, dependency Dependency) int {
	for i, pkg in packages {
		if package_satisfies_dependency(pkg, dependency) { return i }
	}
	return -1
}

pub fn find_satisfier(packages []&Package, dependency Dependency) ?&Package {
	i := find_satisfier_position(packages, dependency)
	if i < 0 { return none }
	return packages[i]
}

struct SatisfierLookup {
	packages []&Package
mut:
	budget int
	index  &DependencyIndex = unsafe { nil }
}

// Only build the index after linear queries have examined this whole list's
// worth of candidates. Cold metadata must be read in the linear scan order.
fn (mut lookup SatisfierLookup) find(dep Dependency) ?&Package {
	if lookup.packages.len == 0 { return none }
	if lookup.budget == 0 {
		lookup.budget = -1
		first_owner := lookup.packages[0].owner
		if (first_owner == unsafe { nil } || !first_owner.released)
			&& lookup.packages.all(it.desc_loaded && voidptr(it.owner) == voidptr(first_owner)) {
			lookup.index = dependency_index(lookup.packages, [], true)
		}
	}
	if lookup.index == unsafe { nil } {
		i := find_satisfier_position(lookup.packages, dep)
		if lookup.budget > 0 {
			scanned := if i >= 0 { i + 1 } else { lookup.packages.len }
			lookup.budget = if scanned < lookup.budget { lookup.budget - scanned } else { 0 }
		}
		if i < 0 { return none }
		return lookup.packages[i]
	}
	first := lookup.packages[0]
	if first.name == dep.name() && version_satisfies(first.version, dep) { return first }
	// The linear lookup clears the common owner's error once it checks the
	// first package's provisions. A first-position literal bypasses that check.
	if first.owner != unsafe { nil } {
		mut owner := first.owner
		owner.check() or { return find_satisfier(lookup.packages, dep) }
	}
	for link := lookup.index.head(dep.name()); link != 0; {
		entry := lookup.index.links[link - 1]
		pkg := lookup.packages[entry.position]
		if pkg.satisfies(dep) { return pkg }
		link = entry.next
	}
	return none
}

fn satisfier_lookup(packages []&Package, all_loaded bool) SatisfierLookup {
	budget := if all_loaded && packages.len > 1 { packages.len } else { -1 }
	return SatisfierLookup{ packages: packages, budget: budget }
}

fn depends_on(pkg &Package, dependency &Package) bool {
	// deps.c gets this list through alpm_pkg_get_depends, which clears its owner.
	if pkg.owner != unsafe { nil } {
		mut owner := pkg.owner
		owner.check() or { return false }
	}
	dependency_metadata(pkg)
	dependency_metadata(dependency)
	for dep in pkg.depends {
		if dependency.satisfies(dep) { return true }
	}
	return false
}

fn check_dependency_version(dependency Dependency, ignore_versions bool) Dependency {
	return if ignore_versions {
		Dependency{ ...dependency, mod: .any }
	} else {
		dependency
	}
}

fn assumed_satisfies(assumed []Dependency, dependency Dependency) bool {
	return assumed.any(provision_satisfies(it, dependency))
}

// existing broken dependencies stay outside the reverse check; only newly broken
// dependencies have a causing package. every forward failure is reported.
pub fn check_dependencies(installed []&Package, remove []&Package, upgrade []&Package, options DependencyCheckOptions) []MissingDependency {
	mut untouched := []&Package{}
	mut modified := []&Package{}
	if installed.len > 0 {
		changed := dependency_index(upgrade, remove, false)
		for pkg in installed {
			if changed.has_name(pkg.name) {
				if options.reverse { modified << pkg }
			} else {
				untouched << pkg
			}
		}
	}
	all_loaded := installed.all(it.desc_loaded) && upgrade.all(it.desc_loaded)
	mut upgraded_lookup := satisfier_lookup(upgrade, all_loaded)
	mut untouched_lookup := satisfier_lookup(untouched, all_loaded)
	mut modified_lookup := satisfier_lookup(modified, all_loaded)
	mut missing := []MissingDependency{}
	for pkg in upgrade {
		dependency_metadata(pkg)
		for original in pkg.depends {
			dep := check_dependency_version(original, options.ignore_versions)
			if _ := upgraded_lookup.find(dep) { continue }
			if _ := untouched_lookup.find(dep) { continue }
			if assumed_satisfies(options.assumed, dep) { continue }
			missing << MissingDependency{ target: pkg.name, dependency: dep }
		}
	}
	if options.reverse {
		for pkg in untouched {
			dependency_metadata(pkg)
			for original in pkg.depends {
				dep := check_dependency_version(original, options.ignore_versions)
				causing := modified_lookup.find(dep) or { continue }
				if _ := upgraded_lookup.find(dep) { continue }
				if _ := untouched_lookup.find(dep) { continue }
				if assumed_satisfies(options.assumed, dep) { continue }
				missing << MissingDependency{ target: pkg.name, dependency: dep, causing_package: causing.name }
			}
		}
	}
	return missing
}

fn select_removal_dependencies(mut from []&Package, mut to []&Package, pkg &Package, include_explicit bool) {
	dependency_metadata(pkg)
	if pkg.depends.len == 0 { return }
	mut kept := 0
	for i, candidate in from {
		dependency_metadata(candidate)
		if (include_explicit || candidate.reason == .depend) && depends_on(pkg, candidate) {
			to << candidate
		} else {
			if kept != i { from[kept] = candidate }
			kept++
		}
	}
	from.trim(kept)
}

// these are borrowed package identities. the transaction owns any copies needed
// for removal; tracing itself never changes installed metadata or reasons.
pub fn recursive_removals(installed []&Package, targets []&Package, include_explicit bool) []&Package {
	target_names := dependency_index(targets, [], false)
	mut keep := installed.filter(!target_names.has_name(it.name))
	mut selected := []&Package{}
	for pkg in targets {
		select_removal_dependencies(mut keep, mut selected, pkg, include_explicit)
	}
	for index := 0; index < selected.len; index++ {
		select_removal_dependencies(mut keep, mut selected, selected[index], include_explicit)
	}
	for index := 0; index < keep.len && selected.len > 0; index++ {
		select_removal_dependencies(mut selected, mut keep, keep[index], true)
	}
	mut result := targets.clone()
	result << selected
	return result
}
