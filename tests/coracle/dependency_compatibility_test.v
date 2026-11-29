module coracle

import nspkg.engine
import nspkg as facade
import nspkg.tests.archivefixtures
import os

// these symbols are used only as transitional C oracles.
fn C.oracle_alpm_find_satisfier(pkgs &List, specification &u8) &Package
fn C.oracle_alpm_depmissing_free(missing &DepMissing)
fn C.oracle_alpm_fileconflict_free(conflict &FileConflict)

fn dependency_fixture(name string, version string, depends []string, provides []string, conflicts []string) archivefixtures.Entry {
	return archivefixtures.Entry{
		name: '${name}-${version}/desc'
		text: '%FILENAME%\n${name}-${version}-any.pkg.tar.zst\n\n%DEPENDS%\n${depends.join('\n')}\n\n%PROVIDES%\n${provides.join('\n')}\n\n%CONFLICTS%\n${conflicts.join('\n')}\n\n'
	}
}

fn dependency_package_list(packages []&Package) &List {
	mut result := &List(unsafe { nil })
	for pkg in packages {
		assert (&result).append(pkg) != unsafe { nil }
	}
	return result
}

fn dependency_missing_strings(list &List) []string {
	mut result := []string{}
	for node := unsafe { list }; node != unsafe { nil }; node = node.next {
		missing := unsafe { &DepMissing(node.data) }
		result << '${cstring_to_vstring_or_none(missing.target)}|${missing.depend.compute_string()}|${cstring_to_vstring_or_none(missing.causingpkg)}'
		missing.free()
	}
	list.free()
	return result
}

fn dependency_conflict_strings(list &List) []string {
	mut result := []string{}
	for node := unsafe { list }; node != unsafe { nil }; node = node.next {
		conflict := unsafe { &Conflict(node.data) }
		result << '${conflict.package1.get_name()}|${conflict.package2.get_name()}|${conflict.reason.compute_string()}'
		conflict.free()
	}
	list.free()
	return result
}

fn dependency_public_missing_strings(list &facade.List) []string {
	mut result := []string{}
	for node := unsafe { list }; node != unsafe { nil }; node = node.next {
		missing := unsafe { &facade.DepMissing(node.data) }
		result << '${cstring_to_vstring_or_none(missing.target)}|${missing.depend.compute_string()}|${cstring_to_vstring_or_none(missing.causingpkg)}'
		missing.free()
	}
	list.free()
	return result
}

fn dependency_public_conflict_strings(list &facade.List) []string {
	mut result := []string{}
	for node := unsafe { list }; node != unsafe { nil }; node = node.next {
		conflict := unsafe { &facade.Conflict(node.data) }
		result << '${conflict.package1.get_name()}|${conflict.package2.get_name()}|${conflict.reason.compute_string()}'
		conflict.free()
	}
	list.free()
	return result
}

fn test_native_dependency_checks_match_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-dependency-parity-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	os.mkdir_all(os.join_path(dir, 'local'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
	for entry in [dependency_fixture('library', '2-1', [], ['virtual=2'], []),
		dependency_fixture('client', '1-1', ['virtual>=2', 'already-broken'], [], [])] {
		path := os.join_path(dir, 'local', entry.name)
		os.mkdir_all(os.dir(path))!
		os.write_file(path, entry.text)!
	}
	archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), [
		dependency_fixture('library', '3-1', [], [], []),
		dependency_fixture('client', '2-1', ['virtual>=3', 'missing>=2: explanation'], [], []),
		dependency_fixture('provider', '3-1', [], ['virtual=3'], []),
	], false)!
	old := initialize('/', dir)!
	defer { old.release() or { eprintln(err) } }
	ref_local := old.get_localdb()!
	ref_sync := old.register_syncdb('core', 0)!
	mut native := engine.initialize('/', dir)!
	defer { native.release() or { eprintln(err) } }
	mut local := native.local_database()!
	mut sync := native.register_syncdb('core', 0)!
	installed := local.package_cache()!
	ref_installed := ref_local.get_pkgcache() or { return error('missing C local cache') }
	public := facade.initialize('/', dir)!
	defer { public.release() or { eprintln(err) } }
	public_local := public.get_localdb()!
	public_sync := public.register_syncdb('core', 0)!
	public_installed := public_local.get_pkgcache() or { return error('missing public local cache') }
	for mode in 0 .. 3 {
		ignore_versions := mode == 2
		if mode != 0 {
			assert C.oracle_alpm_trans_init(old, C.ALPM_TRANS_FLAG_NOLOCK | if ignore_versions {
				C.ALPM_TRANS_FLAG_NODEPVERSION
			} else {
				0
			}) == 0
			mut flags := facade.TransFlag.nolock
			if ignore_versions { flags |= .no_depversion }
			public.trans_init(flags)!
			assert public.trans_get_flags() == flags
		}
		for assumed in [false, true] {
			mut assumptions := []engine.Dependency{}
			if assumed {
				for specification in ['virtual=3', 'missing=2'] {
					dep := dep_from_string(specification)
					old.option_add_assumeinstalled(dep)!
					dep.free()
					public_dep := facade.dep_from_string(specification)
					public.option_add_assumeinstalled(public_dep)!
					public_dep.free()
					assumptions << engine.dep_from_string(specification)
				}
			}
			for reverse in [false, true] {
				for upgrades in [[]string{}, ['library'], ['client'], ['library', 'client'],
					['provider', 'client']] {
					for remove_library in [false, true] {
						mut remove := []&engine.Package{}
						mut ref_remove_pkgs := []&Package{}
						mut public_remove := &facade.List(unsafe { nil })
						if remove_library {
							remove << local.get_pkg('library') or { return error('missing native library') }
							ref_remove_pkgs << ref_local.get_pkg('library') or { return error('missing C library') }
							found := public_local.get_pkg('library') or { return error('missing public library') }
							assert (&public_remove).append(found) != unsafe { nil }
						}
						mut upgrade := []&engine.Package{}
						mut ref_upgrade_pkgs := []&Package{}
						mut public_upgrade := &facade.List(unsafe { nil })
						for name in upgrades {
							upgrade << sync.get_pkg(name) or { return error('missing native target') }
							ref_upgrade_pkgs << ref_sync.get_pkg(name) or { return error('missing C target') }
							found := public_sync.get_pkg(name) or { return error('missing public target') }
							assert (&public_upgrade).append(found) != unsafe { nil }
						}
						ref_remove := dependency_package_list(ref_remove_pkgs)
						ref_upgrade := dependency_package_list(ref_upgrade_pkgs)
						if _ := old.register_syncdb('', 0) {
							assert false
						}
						if _ := public.register_syncdb('', 0) {
							assert false
						}
						want := dependency_missing_strings(old.checkdeps(ref_installed, ref_remove, ref_upgrade, int(reverse)))
						public_missing := public.checkdeps(public_installed, public_remove, public_upgrade, int(reverse))
						assert int(public.errno()) == int(old.errno())
						assert dependency_public_missing_strings(public_missing) == want, '${mode}, ${assumed}, ${reverse}, ${upgrades}, ${remove_library}'
						actual := engine.check_dependencies(installed, remove, upgrade, engine.DependencyCheckOptions{
							reverse:         reverse
							ignore_versions: ignore_versions
							assumed:         assumptions
						}).map('${it.target}|${it.dependency.compute_string()}|${it.causing_package}')
						assert actual == want, '${ignore_versions}, ${assumed}, ${reverse}, ${upgrades}, ${remove_library}'
						ref_remove.free()
						ref_upgrade.free()
						public_remove.free()
						public_upgrade.free()
					}
				}
			}
			for specification in ['virtual=3', 'missing=2'] {
				dep := dep_from_string(specification)
				old.option_remove_assumeinstalled(dep)!
				dep.free()
				public_dep := facade.dep_from_string(specification)
				public.option_remove_assumeinstalled(public_dep)!
				public_dep.free()
			}
		}
		if mode != 0 {
			old.trans_release()!
			public.trans_release()!
		}
	}
}

fn test_native_conflicts_and_first_satisfier_match_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-conflict-parity-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), [
		dependency_fixture('a', '1-1', [], [], ['virtual>=2', 'b', 'virtual', 'a']),
		dependency_fixture('b', '2-1', [], ['virtual=2'], ['a']),
		dependency_fixture('c', '3-1', [], ['virtual', 'other=2'], ['virtual']),
		dependency_fixture('virtual', '1-1', [], [], []),
	], false)!
	old := initialize('/', dir)!
	defer { old.release() or { eprintln(err) } }
	refdb := old.register_syncdb('core', 0)!
	refcache := refdb.get_pkgcache() or { return error('missing C cache') }
	mut native := engine.initialize('/', dir)!
	defer { native.release() or { eprintln(err) } }
	mut db := native.register_syncdb('core', 0)!
	packages := db.package_cache()!
	actual := engine.find_conflicts(packages).map('${it.package1.name}|${it.package2.name}|${it.reason.compute_string()}')
	want_conflicts := dependency_conflict_strings(old.checkconflicts(refcache))
	assert actual == want_conflicts
	public := facade.initialize('/', dir)!
	defer { public.release() or { eprintln(err) } }
	public_db := public.register_syncdb('core', 0)!
	public_cache := public_db.get_pkgcache() or { return error('missing public cache') }
	if _ := old.register_syncdb('', 0) {
		assert false
	}
	if _ := public.register_syncdb('', 0) {
		assert false
	}
	public_conflicts := public.checkconflicts(public_cache)
	reference_conflicts := old.checkconflicts(refcache)
	assert int(public.errno()) == int(old.errno())
	assert dependency_public_conflict_strings(public_conflicts) == dependency_conflict_strings(reference_conflicts)
	for specification in ['virtual', 'virtual>=2', 'virtual>2', 'other>=2', 'other>2', 'a', 'a>1-1',
		'absent'] {
		want := C.oracle_alpm_find_satisfier(refcache, specification.str)
		if found := public_cache.find_satisfier(specification) {
			assert want != unsafe { nil }
			assert found.get_name() == want.get_name()
		} else {
			assert want == unsafe { nil }
		}
		if found := refcache.find_satisfier(specification) {
			assert voidptr(found) == voidptr(want)
		} else {
			assert want == unsafe { nil }
		}
		if found := engine.find_satisfier(packages, engine.dep_from_string(specification)) {
			assert want != unsafe { nil }
			assert found.name == want.get_name()
		} else {
			assert want == unsafe { nil }
		}
	}
}

fn test_native_dependency_order_matches_libalpm_prepare() ! {
	for scenario in ['direct', 'intermediary', 'cycle', 'closure'] {
		dir := os.join_path(os.vtmp_dir(), 'alpm-order-parity-${os.getpid()}-${scenario}')
		os.mkdir_all(os.join_path(dir, 'sync'))!
		os.mkdir_all(os.join_path(dir, 'local'))!
		defer { os.rmdir_all(dir) or { eprintln(err) } }
		os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
		mut entries := []archivefixtures.Entry{}
		mut names := []string{}
		match scenario {
			'closure' {
				entries = [dependency_fixture('a', '1-1', ['b'], [], []),
					dependency_fixture('b', '1-1', ['c'], [], []),
					dependency_fixture('c', '1-1', [], [], [])]
				names = ['a']
			}
			'direct' {
				entries = [dependency_fixture('a', '1-1', ['c'], [], []),
					dependency_fixture('b', '1-1', ['a'], [], []),
					dependency_fixture('c', '1-1', [], [], []),
					dependency_fixture('d', '1-1', [], [], [])]
				names = ['a', 'b', 'c', 'd']
			}
			'intermediary' {
				entries = [dependency_fixture('a', '1-1', ['bridge'], [], []),
					dependency_fixture('c', '1-1', [], [], [])]
				names = ['a', 'c']
				bridge := dependency_fixture('bridge', '1-1', ['c'], [], [])
				os.mkdir_all(os.join_path(dir, 'local', 'bridge-1-1'))!
				os.write_file(os.join_path(dir, 'local', bridge.name), bridge.text)!
			}
			else {
				entries = [dependency_fixture('a', '1-1', ['b'], [], []),
					dependency_fixture('b', '1-1', ['a'], [], [])]
				names = ['a', 'b']
			}
		}
		archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), entries, false)!
		old := initialize('/', dir)!
		defer { old.release() or { eprintln(err) } }
		refdb := old.register_syncdb('core', 0)!
		mut native := engine.initialize('/', dir)!
		defer { native.release() or { eprintln(err) } }
		mut local := native.local_database()!
		mut db := native.register_syncdb('core', 0)!
		mut targets := []&engine.Package{}
		old.trans_init(.nolock)!
		for name in names {
			old.add_pkg(refdb.get_pkg(name) or { return error('missing C target') })!
			targets << db.get_pkg(name) or { return error('missing native target') }
		}
		old.trans_prepare()!
		installed := local.package_cache()!
		fake_local := installed.filter(engine.find_package(targets, it.name) == none)
		mut resolved := []&engine.Package{}
		for target in targets {
			closure := native.resolve_dependencies(fake_local, target, targets, resolved, [], false)!
			assert closure.success
			resolved = closure.packages.clone()
		}
		assert engine.order_dependencies(resolved, installed, [], false).packages.map(it.name) == old.trans_get_add().pkgs().map(it.get_name()), scenario
		old.trans_release()!
	}
}

struct ResolverParityAnswers {
mut:
	allowed bool
	choice  int
	trace   []string
}

fn resolver_reference_question(context voidptr, question &Question) {
	mut answers := unsafe { &ResolverParityAnswers(context) }
	mut result := unsafe { &QuestionAny(question) }
	match unsafe { question.type_ } {
		.install_ignorepkg {
			answers.trace << 'ignore:' + unsafe { question.install_ignorepkg.pkg }.get_name()
			result.answer = i32(answers.allowed)
		}
		.select_provider {
			mut providers := unsafe { question.select_provider.providers }
			answers.trace << 'providers:' + providers.pkgs().map(it.get_name()).join(',')
			result.answer = i32(answers.choice)
		}
		else {
			assert false, 'unexpected question'
		}
	}
}

fn resolver_native_ignore(context voidptr, pkg &engine.Package) bool {
	mut answers := unsafe { &ResolverParityAnswers(context) }
	answers.trace << 'ignore:' + pkg.name
	return answers.allowed
}

fn resolver_native_provider(context voidptr, dependency engine.Dependency, packages []&engine.Package) int {
	mut answers := unsafe { &ResolverParityAnswers(context) }
	assert dependency.name() == 'virtual'
	answers.trace << 'providers:' + packages.map(it.name).join(',')
	return answers.choice
}

fn test_native_repository_provider_policy_matches_libalpm() ! {
	for installed_provider in [false, true] {
		dir := os.join_path(os.vtmp_dir(), 'alpm-provider-parity-${os.getpid()}-${installed_provider}')
		os.mkdir_all(os.join_path(dir, 'sync'))!
		defer { os.rmdir_all(dir) or { eprintln(err) } }
		if installed_provider {
			os.mkdir_all(os.join_path(dir, 'local', 'b-provider-0-1'))!
			os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
			os.write_file(os.join_path(dir, 'local', 'b-provider-0-1', 'desc'), '')!
		}
		archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), [
			dependency_fixture('a-provider', '1-1', [], ['virtual=2', 'other'], []),
			dependency_fixture('b-provider', '1-1', [], ['virtual=2'], []),
			dependency_fixture('self', '1-1', [], ['self=2'], []),
		], false)!
		archivefixtures.write(os.join_path(dir, 'sync', 'extra.db'), [
			dependency_fixture('virtual', '1-1', [], [], []),
			dependency_fixture('a-provider', '3-1', [], ['virtual=3'], []),
		], false)!
		old := initialize('/', dir)!
		defer { old.release() or { eprintln(err) } }
		old.register_syncdb('core', 0)!
		ref_extra := old.register_syncdb('extra', 0)!
		refdbs := old.get_syncdbs()!
		mut native := engine.initialize('/', dir)!
		defer { native.release() or { eprintln(err) } }
		core := native.register_syncdb('core', 0)!
		mut extra := native.register_syncdb('extra', 0)!
		mut reference_answers := &ResolverParityAnswers{}
		mut native_answers := &ResolverParityAnswers{}
		old.option_set_questioncb(resolver_reference_question, reference_answers)!
		native.set_dependency_questions(engine.DependencyQuestions{ context: native_answers, install_ignored: resolver_native_ignore, select_provider: resolver_native_provider })!
		for ignored in [false, true] {
			if ignored {
				old.option_add_ignore_pkg('*-provider')!
				native.add_string_list(.ignore_packages, '*-provider')!
			}
			for allowed in [false, true] {
				for choice in [0, 1, -1, 999] {
					for extra_enabled in [false, true] {
						extra.set_usage(if extra_enabled { 15 } else { 2 })!
						ref_extra.set_usage(if extra_enabled { db_usage_all } else { .search })!
						for specification in ['virtual', 'virtual>=2', 'virtual>3', 'other', 'self>=2',
							'absent'] {
							reference_answers.allowed = allowed
							reference_answers.choice = choice
							reference_answers.trace = []string{}
							native_answers.allowed = allowed
							native_answers.choice = choice
							native_answers.trace = []string{}
							want := C.oracle_alpm_find_dbs_satisfier(old, refdbs, specification.str)
							if found := native.find_database_satisfier([core, extra], specification) {
								assert want != unsafe { nil }, specification
								assert '${found.name}|${found.version}' == '${want.get_name()}|${want.get_version()}', specification
							} else {
								assert want == unsafe { nil }, specification
								assert int(native.errno()) == int(old.errno()), specification
							}
							assert native_answers.trace == reference_answers.trace, specification
						}
					}
				}
			}
		}
	}
}

fn test_native_recursive_removal_matches_libalpm_prepare() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-recursive-parity-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'local'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
	for entry in [dependency_fixture('top', '1-1', ['a', 'b'], [], []),
		dependency_fixture('a', '1-1', ['leaf'], [], []),
		dependency_fixture('b', '1-1', ['leaf'], [], []),
		dependency_fixture('leaf', '1-1', [], [], [])] {
		path := os.join_path(dir, 'local', entry.name)
		os.mkdir_all(os.dir(path))!
		reason := if entry.name.starts_with('a-') || entry.name.starts_with('leaf-') {
			1
		} else {
			0
		}
		os.write_file(path, entry.text + '%REASON%\n${reason}\n\n')!
		os.write_file(os.join_path(os.dir(path), 'files'), '')!
	}
	old := initialize('/', dir)!
	defer { old.release() or { eprintln(err) } }
	refdb := old.get_localdb()!
	mut native := engine.initialize('/', dir)!
	defer { native.release() or { eprintln(err) } }
	mut db := native.local_database()!
	installed := db.package_cache()!
	for include_explicit in [false, true] {
		flags := C.ALPM_TRANS_FLAG_NOLOCK | C.ALPM_TRANS_FLAG_RECURSE | if include_explicit {
			C.ALPM_TRANS_FLAG_RECURSEALL
		} else {
			0
		}
		assert C.oracle_alpm_trans_init(old, flags) == 0
		old.remove_pkg(refdb.get_pkg('top') or { return error('missing C target') })!
		old.trans_prepare()!
		target := db.get_pkg('top') or { return error('missing native target') }
		selected := engine.recursive_removals(installed, [target], include_explicit)
		assert engine.order_dependencies(selected, installed, [], true).packages.map(it.name) == old.trans_get_remove().pkgs().map(it.get_name())
		old.trans_release()!
	}
}
