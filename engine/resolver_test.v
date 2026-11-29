module engine

import nspkg.tests.archivefixtures
import os

fn resolver_entry(name string, version string, depends []string, provides []string) archivefixtures.Entry {
	return archivefixtures.Entry{ name: '${name}-${version}/desc', text: '%DEPENDS%\n${depends.join('\n')}\n\n%PROVIDES%\n${provides.join('\n')}\n\n' }
}

struct ResolverAnswers {
mut:
	allowed   bool
	choice    int
	ignored   []string
	providers []string
}

fn resolver_allow(context voidptr, pkg &Package) bool {
	mut answers := unsafe { &ResolverAnswers(context) }
	answers.ignored << pkg.name
	return answers.allowed
}

fn resolver_choose(context voidptr, dependency Dependency, providers []&Package) int {
	mut answers := unsafe { &ResolverAnswers(context) }
	assert dependency.name() == 'virtual'
	answers.providers = providers.map(it.name)
	return answers.choice
}

fn test_resolver_literals_providers_ignore_and_questions() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-resolver-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), [
		resolver_entry('a-provider', '1-1', [], ['virtual=2']),
		resolver_entry('b-provider', '1-1', [], ['virtual=2']),
		resolver_entry('self', '1-1', [], ['self=2']),
	], false)!
	archivefixtures.write(os.join_path(dir, 'sync', 'extra.db'), [
		resolver_entry('virtual', '1-1', [], []),
		resolver_entry('a-provider', '3-1', [], ['virtual=3']),
	], false)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	mut core := handle.register_syncdb('core', 0)!
	mut extra := handle.register_syncdb('extra', 0)!
	dbs := [core, extra]
	assert (handle.find_database_satisfier(dbs, 'virtual') or { return error('literal missing') }).name == 'virtual'
	assert (handle.find_database_satisfier(dbs, 'virtual>=2') or { return error('provider missing') }).name == 'a-provider'
	assert handle.find_database_satisfier(dbs, 'self>=2') == none
	assert handle.errno() == .pkg_not_found
	mut answers := &ResolverAnswers{ choice: 1 }
	handle.set_dependency_questions(DependencyQuestions{ context: answers, install_ignored: resolver_allow, select_provider: resolver_choose })!
	assert (handle.find_database_satisfier(dbs, 'virtual>=2') or { return error('selection missing') }).name == 'b-provider'
	assert answers.providers == ['a-provider', 'b-provider', 'a-provider']
	answers.choice = -1
	assert handle.find_database_satisfier(dbs, 'virtual>=2') == none
	assert handle.errno() == .pkg_not_found
	handle.add_string_list(.ignore_packages, '*-provider')!
	assert handle.find_database_satisfier(dbs, 'virtual>=2') == none
	assert handle.errno() == .pkg_ignored
	assert answers.ignored == ['a-provider', 'b-provider', 'a-provider']
	answers.allowed = true
	answers.choice = 1
	assert (handle.find_database_satisfier(dbs, 'virtual>=2') or { return error('accepted provider missing') }).name == 'b-provider'
	assert handle.resolve_database_dependency(dbs, dep_from_string('virtual>=2'), [], false) == none
	handle.set_string_list(.ignore_packages, [])!
	mut local := handle.local_database()!
	entry := resolver_entry('b-provider', '0-1', [], [])
	os.mkdir_all(os.join_path(local.path, 'b-provider-0-1'))!
	os.write_file(os.join_path(local.path, entry.name), entry.text)!
	local.invalidate()!
	answers.choice = -1
	assert (handle.find_database_satisfier(dbs, 'virtual>=2') or { return error('installed provider missing') }).name == 'b-provider'
	answers.choice = 0
	assert (handle.resolve_database_dependency(dbs, dep_from_string('virtual>=2'), [core.get_pkg('b-provider') or { return error('missing excluded package') }], false) or { return error('nonexcluded provider missing') }).name == 'a-provider'
	core.set_usage(2)!
	extra.set_usage(2)!
	assert handle.find_database_satisfier(dbs, 'virtual') == none
	assert handle.find_database_satisfier([], 'virtual') == none
	assert handle.errno() == .wrong_args
}

fn test_dependency_resolution_cycles_preferred_and_rollback() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-resolve-closure-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), [
		resolver_entry('a', '1-1', ['b'], []),
		resolver_entry('b', '1-1', ['a'], []),
		resolver_entry('bad', '1-1', ['absent'], []),
		resolver_entry('good', '1-1', [], []),
		resolver_entry('root', '1-1', ['good', 'bad'], []),
		resolver_entry('preferred', '2-1', ['absent'], []),
	], false)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	mut db := handle.register_syncdb('core', 0)!
	a := db.get_pkg('a') or { return error('a missing') }
	cycle := handle.resolve_dependencies([], a, [], [], [], false)!
	assert cycle.success
	assert cycle.packages.map(it.name) == ['a', 'b']
	assert cycle.missing.len == 0
	root := db.get_pkg('root') or { return error('root missing') }
	failed := handle.resolve_dependencies([], root, [], [a], [], false)!
	assert !failed.success
	assert failed.packages.map(it.name) == ['a']
	assert failed.missing.map('${it.target}|${it.dependency.compute_string()}') == [
		'bad|absent',
		'root|bad',
	]
	assert handle.errno() == .unsatisfied_deps
	handle.add_assumed(dep_from_string('absent'))!
	resolved := handle.resolve_dependencies([], root, [], [], [], false)!
	assert resolved.success
	assert resolved.packages.map(it.name) == ['root', 'good', 'bad']
	preferred := &Package{ name: 'preferred', version: '1-1', desc_loaded: true }
	consumer := &Package{ name: 'consumer', version: '1-1', depends: [dep_from_string('preferred')], desc_loaded: true }
	chosen := handle.resolve_dependencies([], consumer, [preferred], [], [], false)!
	assert chosen.success
	assert chosen.packages[1].version == '1-1'
	versioned := &Package{ name: 'versioned', version: '1-1', depends: [dep_from_string('good>=2')], desc_loaded: true }
	assert !handle.resolve_dependencies([], versioned, [], [], [], false)!.success
	assert handle.resolve_dependencies([], versioned, [], [], [], true)!.success
}

fn test_new_version_uses_first_repository_without_usage_filter() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-new-version-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), [resolver_entry('pkg', '1-1', [], [])], false)!
	archivefixtures.write(os.join_path(dir, 'sync', 'extra.db'), [resolver_entry('pkg', '3-1', [], [])], false)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	mut core := handle.register_syncdb('core', 0)!
	mut extra := handle.register_syncdb('extra', 0)!
	pkg := &Package{ name: 'pkg', version: '1-1', desc_loaded: true }
	assert find_new_version(pkg, [core, extra]) == none
	core.set_usage(0)!
	extra.set_usage(0)!
	assert (find_new_version(pkg, [extra, core]) or { return error('upgrade missing') }).version == '3-1'
}

fn test_failed_resolution_branch_discards_descendants_and_preserves_siblings() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-resolve-fallback-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'local', 'fallback-1-1'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
	os.write_file(os.join_path(dir, 'local', 'fallback-1-1', 'desc'), '')!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	prefix := &Package{ name: 'prefix', version: '1-1', desc_loaded: true }
	root := &Package{ name: 'root', version: '1-1', depends: ['good', 'fallback', 'tail'].map(dep_from_string(it)), desc_loaded: true }
	good := &Package{ name: 'good', version: '1-1', desc_loaded: true }
	fallback := &Package{ name: 'fallback', version: '1-1', depends: ['ephemeral', 'absent'].map(dep_from_string(it)), desc_loaded: true }
	ephemeral := &Package{ name: 'ephemeral', version: '1-1', desc_loaded: true }
	tail := &Package{ name: 'tail', version: '1-1', depends: [dep_from_string('good')], desc_loaded: true }
	mut original := [prefix]
	preferred := [good, fallback, ephemeral, tail]
	resolved := handle.resolve_dependencies([], root, preferred, original, [], false)!
	assert resolved.success
	assert resolved.missing.len == 0
	assert resolved.packages.map(it.name) == ['prefix', 'root', 'good', 'tail']
	assert original.map(it.name) == ['prefix']
	original << ephemeral
	assert resolved.packages.map(it.name) == ['prefix', 'root', 'good', 'tail']
}

struct ResolverRemovalRename {
mut:
	removal   &Package
	rename_at int
	starts    int
}

fn rename_resolver_removal(context voidptr, level LogLevel, message string) {
	if level != .debug || message != 'started resolving dependencies\n' { return }
	mut state := unsafe { &ResolverRemovalRename(context) }
	state.starts++
	if state.starts == state.rename_at { state.removal.name = 'other' }
}

fn test_resolver_observes_removal_names_after_each_branch_callback() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-resolve-removal-rename-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	provider := &Package{ name: 'provider', provides: [dep_from_string('cap')], desc_loaded: true }
	child := &Package{ name: 'child', depends: [dep_from_string('cap')], desc_loaded: true }
	parent := &Package{ name: 'parent', depends: [dep_from_string('child')], desc_loaded: true }
	for index, target in [child, parent] {
		mut state := &ResolverRemovalRename{ removal: &Package{ name: 'provider' }, rename_at: index + 1 }
		handle.set_log_callback(rename_resolver_removal, state)!
		result := handle.resolve_dependencies([provider], target, [child], [], [state.removal], false)!
		assert result.success
		assert result.packages.map(it.name) == if index == 0 {
			['child']
		} else {
			['parent', 'child']
		}
		assert state.starts == index + 1
	}
	// The transaction initially excludes explicit targets. Each resolver branch
	// checks removals after the callback, using the same installed snapshot.
	mut state := &ResolverRemovalRename{ removal: &Package{ name: 'provider' }, rename_at: 1 }
	handle.set_log_callback(rename_resolver_removal, state)!
	mut trans := Transaction{ flags: .no_conflicts, add: [child], remove: [state.removal] }
	assert handle.prepare_install(mut trans, [provider])!.success
	assert trans.add.map(it.name) == ['child']
}
