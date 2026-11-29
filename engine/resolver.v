// repository preference and provider questions follow pacman lib/libalpm/deps.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

pub type IgnorePackageQuestion = fn (voidptr, &Package) bool
pub type ProviderQuestion = fn (voidptr, Dependency, []&Package) int
pub type SkipUnresolvableQuestion = fn (voidptr, []&Package) bool
pub type RemoveConflictQuestion = fn (voidptr, PackageConflict) bool
pub type ReplacePackageQuestion = fn (voidptr, &Package, &Package, &Database) bool

pub struct DependencyQuestions {
pub:
	context           voidptr
	install_ignored   IgnorePackageQuestion    = unsafe { nil }
	select_provider   ProviderQuestion         = unsafe { nil }
	skip_unresolvable SkipUnresolvableQuestion = unsafe { nil }
	remove_conflict   RemoveConflictQuestion   = unsafe { nil }
	replace_package   ReplacePackageQuestion   = unsafe { nil }
}

pub fn (mut handle Handle) set_dependency_questions(questions DependencyQuestions) ! {
	handle.check()!
	handle.dependency_questions = questions
}

fn (mut handle Handle) allow_dependency(pointer &Package, prompt bool) bool {
	mut pkg := unsafe { pointer }
	ignored := handle.should_ignore(mut pkg) or { return false }
	if !ignored { return true }
	if !prompt {
		if handle.has_log_callback() {
			handle.log(.warning, localized_message('ignoring package %s-%s\n', pkg.name, pkg.version))
		}
		return false
	}
	questions := handle.dependency_questions
	return prompt && voidptr(questions.install_ignored) != unsafe { nil }
		&& questions.install_ignored(questions.context, pkg)
}

fn (mut handle Handle) resolve_database_dependency(databases []&Database, dependency Dependency, excluding []&Package, prompt bool) ?&Package {
	mut ignored := false
	for pointer in databases {
		mut db := unsafe { pointer }
		if db.usage & 12 == 0 { continue }
		db.ensure_package_cache_preserving_error() or { continue }
		pkg := db.by_name[dependency.name()] or { continue }
		if !version_satisfies(pkg.version, dependency) { continue }
		if _ := find_package(excluding, pkg.name) { continue }
		if !handle.allow_dependency(pkg, prompt) {
			ignored = true
			continue
		}
		return pkg
	}
	mut providers := []&Package{}
	for pointer in databases {
		mut db := unsafe { pointer }
		if db.usage & 12 == 0 { continue }
		db.ensure_package_cache_preserving_error() or { continue }
		for pkg in db.packages {
			if pkg.name == dependency.name() { continue }
			dependency_metadata(pkg)
			if !pkg.provides.any(provision_satisfies(it, dependency)) { continue }
			if _ := find_package(excluding, pkg.name) { continue }
			if !handle.allow_dependency(pkg, prompt) {
				ignored = true
				continue
			}
			if handle.has_log_callback() {
				handle.log(.debug, 'provider found (${pkg.name} provides ${dependency.name()})\n')
			}
			mut local := handle.local
			local.ensure_package_cache_preserving_error() or { return none }
			if _ := local.by_name[pkg.name] { return pkg }
			providers << pkg
		}
	}
	if providers.len > 0 {
		questions := handle.dependency_questions
		index := if providers.len > 1 && voidptr(questions.select_provider) != unsafe { nil } {
			questions.select_provider(questions.context, dependency, providers.clone())
		} else {
			0
		}
		if index >= 0 && index < providers.len { return providers[index] }
	}
	handle.fail(if ignored { .pkg_ignored } else { .pkg_not_found }, dependency.compute_string())
	return none
}

pub fn (mut handle Handle) find_database_satisfier(databases []&Database, specification string) ?&Package {
	handle.check() or { return none }
	if databases.len == 0 {
		handle.fail(.wrong_args, 'no databases supplied')
		return none
	}
	return handle.resolve_database_dependency(databases, dep_from_string(specification), [], true)
}

pub struct DependencyResolution {
pub:
	packages []&Package
	missing  []MissingDependency
	success  bool
}

// additions are rolled back per package when its dependencies cannot resolve.
pub fn (mut handle Handle) resolve_dependencies(installed []&Package, pkg &Package, preferred []&Package, packages []&Package, remove []&Package, ignore_versions bool) !DependencyResolution {
	handle.require_live()!
	mut resolved := packages.clone()
	result := handle.resolve_dependencies_into(installed, pkg, preferred, mut resolved, remove, ignore_versions)!
	return DependencyResolution{ packages: resolved, missing: result.missing, success: result.success }
}

// Each branch observes removals after its start callback. Lazy metadata reads
// can call back again, so preserve the original partition before loading them.
fn resolution_missing(installed []&Package, remove []&Package, pkg &Package, assumed []Dependency, ignore_versions bool) []MissingDependency {
	if pkg.desc_loaded && pkg.depends.len == 0 { return [] }
	if !pkg.desc_loaded || installed.any(!it.desc_loaded) {
		return check_dependencies(installed, remove, [pkg], DependencyCheckOptions{
			ignore_versions: ignore_versions
			assumed:         assumed
		})
	}
	mut removed := &DependencyIndex(unsafe { nil })
	if remove.len > 0 { removed = dependency_index(remove, [], false) }
	mut missing := []MissingDependency{}
	dependencies: for original in pkg.depends {
		dep := check_dependency_version(original, ignore_versions)
		if package_satisfies_dependency(pkg, dep) { continue }
		for candidate in installed {
			if candidate.name != pkg.name && (removed == unsafe { nil } || !removed.has_name(candidate.name))
				&& package_satisfies_dependency(candidate, dep) {
				continue dependencies
			}
		}
		if !assumed_satisfies(assumed, dep) {
			missing << MissingDependency{ target: pkg.name, dependency: dep }
		}
	}
	return missing
}

// Each branch appends to one buffer. A failed branch truncates its additions,
// retaining successful siblings without copying the entire closure per edge.
fn (mut handle Handle) resolve_dependencies_into(installed []&Package, pkg &Package, preferred []&Package, mut resolved []&Package, remove []&Package, ignore_versions bool) !DependencyResolution {
	handle.require_live()!
	if _ := find_package(resolved, pkg.name) {
		return DependencyResolution{ success: true }
	}
	checkpoint := resolved.len
	resolved << pkg
	handle.log(.debug, 'started resolving dependencies\n')
	handle.check()!
	mut failures := []MissingDependency{}
	missing := resolution_missing(installed, remove, pkg, handle.opts.assumed, ignore_versions)
	for miss in missing {
		if _ := find_satisfier(resolved, miss.dependency) { continue }
		candidate := find_satisfier(preferred, miss.dependency) or {
			handle.resolve_database_dependency(handle.sync_dbs, miss.dependency, resolved, false) or { unsafe { nil } }
		}
		mut candidate_failures := []MissingDependency{}
		if candidate != unsafe { nil } {
			child := handle.resolve_dependencies_into(installed, candidate, preferred, mut resolved, remove, ignore_versions)!
			if child.success {
				if handle.has_log_callback() {
					handle.log(.debug, 'pulling dependency ${candidate.name} (needed by ${pkg.name})\n')
				}
				continue
			}
			candidate_failures = child.missing
		}
		mut local := handle.local_database()!
		if _ := handle.resolve_database_dependency([local], miss.dependency, remove, false) {
			continue
		}
		failures << candidate_failures
		failures << miss
		handle.fail(.unsatisfied_deps, pkg.name)
		if handle.has_log_callback() {
			handle.log(.warning, localized_message('cannot resolve "%s", a dependency of "%s"\n', miss.dependency.compute_string(), pkg.name))
		}
	}
	handle.log(.debug, 'finished resolving dependencies\n')
	if failures.len > 0 {
		resolved.trim(checkpoint)
		return DependencyResolution{ missing: failures }
	}
	return DependencyResolution{ success: true }
}

pub fn find_new_version(pkg &Package, databases []&Database) ?&Package {
	for pointer in databases {
		mut db := unsafe { pointer }
		db.ensure_package_cache() or { continue }
		candidate := db.by_name[pkg.name] or { continue }
		// the first repository carrying the name wins, even if another is newer.
		return if pkg_vercmp(candidate.version, pkg.version) > 0 { candidate } else { none }
	}
	return none
}
