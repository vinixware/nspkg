module engine

fn graph_package(name string, dependencies []string) &Package {
	return &Package{ name: name, version: '1-1', depends: dependencies.map(dep_from_string(it)), desc_loaded: true }
}

fn test_forward_and_reverse_dependency_checks() {
	mut library := graph_package('library', [])
	library.version = '2-1'
	library.provides = [dep_from_string('virtual=2')]
	client := graph_package('client', ['virtual>=2', 'already-broken'])
	mut replacement := graph_package('library', [])
	replacement.version = '3-1'
	installed := [library, client]
	assert check_dependencies(installed, [library], [], reverse: false).len == 0
	missing := check_dependencies(installed, [library], [], reverse: true)
	assert missing.len == 1
	assert missing[0].target == 'client'
	assert missing[0].dependency.compute_string() == 'virtual>=2'
	assert missing[0].causing_package == 'library'
	assert check_dependencies(installed, [], [replacement], reverse: true).len == 1
	replacement.provides = [dep_from_string('virtual=3')]
	assert check_dependencies(installed, [], [replacement], reverse: true).len == 0
	new_client := graph_package('client', ['virtual>=3', 'missing>=2: explanation'])
	forward := check_dependencies(installed, [], [new_client], DependencyCheckOptions{})
	assert forward.map(it.dependency.compute_string()) == ['virtual>=3', 'missing>=2: explanation']
	assert forward.all(it.causing_package == '')
	assert new_client.depends[0].mod == .at_least
	no_versions := check_dependencies(installed, [], [new_client], ignore_versions: true)
	assert no_versions.map(it.dependency.compute_string()) == ['missing: explanation']
	assert new_client.depends[0].mod == .at_least
	assert check_dependencies(installed, [], [new_client],
		assumed: [dep_from_string('virtual=3'), dep_from_string('missing=2')]
	).len == 0
	assert check_dependencies(installed, [], [new_client],
		assumed: [dep_from_string('virtual'), dep_from_string('missing')]
	).len == 2
}

fn test_first_satisfier_preserves_input_order() {
	mut provider := graph_package('provider', [])
	provider.provides = [dep_from_string('virtual=2')]
	literal := graph_package('virtual', [])
	assert voidptr(find_satisfier([provider, literal], dep_from_string('virtual'))?) == voidptr(provider)
	assert voidptr(find_satisfier([literal, provider], dep_from_string('virtual'))?) == voidptr(literal)
	assert find_satisfier([provider, literal], dep_from_string('virtual>=3')) == none
}

fn test_dependency_order_targets_intermediaries_and_cycles() {
	a := graph_package('a', ['c'])
	b := graph_package('b', ['a'])
	c := graph_package('c', [])
	d := graph_package('d', [])
	assert order_dependencies([a, b, c, d], [], [], false).packages.map(it.name) == [
		'c',
		'a',
		'b',
		'd',
	]
	assert order_dependencies([a, b, c, d], [], [], true).packages.map(it.name) == ['d', 'b', 'a',
		'c']
	through := graph_package('through', ['bridge'])
	bridge := graph_package('bridge', ['c'])
	assert order_dependencies([through, c], [bridge], [], false).packages.map(it.name) == [
		'c',
		'through',
	]
	assert order_dependencies([through, c], [bridge], [bridge], false).packages.map(it.name) == [
		'through',
		'c',
	]
	cycle_a := graph_package('cycle-a', ['cycle-b'])
	cycle_b := graph_package('cycle-b', ['cycle-a'])
	cycle := order_dependencies([cycle_a, cycle_b], [], [], false)
	assert cycle.packages.map(it.name) == ['cycle-b', 'cycle-a']
	assert cycle.cycles.len == 1
	assert cycle.cycles[0].package.name == 'cycle-b'
	assert cycle.cycles[0].dependency.name == 'cycle-a'
	self := graph_package('self', ['self'])
	assert order_dependencies([self], [], [], false).packages.map(it.name) == ['self']
	assert order_dependencies([self], [], [], false).cycles.len == 0
	assert order_dependencies([], [a, b, c], [], false).packages.len == 0
}

fn test_dependency_order_uses_an_iterative_walk() {
	mut packages := []&Package{}
	for index in 0 .. 512 {
		dependencies := if index < 511 { ['pkg${index + 1}'] } else { []string{} }
		packages << graph_package('pkg${index}', dependencies)
	}
	ordered := order_dependencies(packages, [], [], false)
	assert ordered.packages.len == 512
	assert ordered.packages.map(it.name) == packages.reverse().map(it.name)
}

fn test_recursive_removal_keeps_explicit_and_shared_dependencies() {
	top := graph_package('top', ['a', 'b'])
	mut a := graph_package('a', ['leaf'])
	a.reason = .depend
	b := graph_package('b', ['leaf'])
	mut leaf := graph_package('leaf', [])
	leaf.reason = .depend
	optional := graph_package('optional', [])
	installed := [top, a, b, leaf, optional]
	assert recursive_removals(installed, [top], false).map(it.name) == ['top', 'a']
	assert recursive_removals(installed, [top], true).map(it.name) == ['top', 'a', 'b', 'leaf']
	assert installed.map(it.reason) == [InstallReason.explicit, .depend, .explicit, .depend, .explicit]
	mut cycle_a := graph_package('cycle-a', ['cycle-b'])
	mut cycle_b := graph_package('cycle-b', ['cycle-a'])
	cycle_a.reason = .depend
	cycle_b.reason = .depend
	cycle_top := graph_package('cycle-top', ['cycle-a'])
	assert recursive_removals([cycle_top, cycle_a, cycle_b], [cycle_top], false).map(it.name) == [
		'cycle-top',
		'cycle-a',
		'cycle-b',
	]
	keeper := graph_package('keeper', ['cycle-b'])
	assert recursive_removals([cycle_top, cycle_a, cycle_b, keeper], [cycle_top], false).map(it.name) == ['cycle-top']
}

fn test_conflicts_preserve_direction_and_first_reason() {
	mut a := graph_package('a', [])
	mut b := graph_package('b', [])
	a.conflicts = ['virtual>=2', 'b', 'virtual', 'a'].map(dep_from_string(it))
	b.provides = [dep_from_string('virtual=2')]
	b.conflicts = [dep_from_string('a')]
	conflicts := find_conflicts([a, b])
	assert conflicts.len == 2
	assert conflicts[0].package1.name == 'a'
	assert conflicts[0].package2.name == 'b'
	assert conflicts[0].reason.compute_string() == 'virtual>=2'
	assert conflicts[1].package1.name == 'b'
	assert conflicts[1].package2.name == 'a'
	old_a := graph_package('a', [])
	outer := find_outer_conflicts([old_a, b], [a])
	assert outer.len == 1
	assert outer[0].package1.name == 'a'
	assert outer[0].package2.name == 'b'
	assert outer[0].reason.compute_string() == 'virtual>=2'
}

fn test_order_edges_follow_vertex_order_across_shared_provisions_and_local_discovery() {
	root := graph_package('root', ['late'])
	consumer := graph_package('consumer', ['shared', 'fourth', 'third', 'shared>=1'])
	third := graph_package('third', [])
	fourth := graph_package('fourth', [])
	mut early := graph_package('early', [])
	early.provides = [dep_from_string('shared=1')]
	mut late := graph_package('late', [])
	late.provides = [dep_from_string('shared=1'), dep_from_string('shared=2')]
	mut edges := []int{}
	vertices := dependency_vertices([root, consumer, third, fourth], [early, late], [], mut edges)
	assert vertices.map(it.pkg.name) == ['root', 'consumer', 'third', 'fourth', 'late', 'early']
	assert edges[vertices[1].next_child..vertices[1].end_child] == [2, 3, 4, 5]
}

fn test_reverse_checks_keep_first_versioned_provider_after_an_unsatisfied_lookup() {
	mut older := graph_package('old', [])
	older.provides = [dep_from_string('library=1')]
	mut newer := graph_package('new', [])
	newer.provides = [dep_from_string('library=2')]
	literal := graph_package('library', [])
	client := graph_package('client', ['unrelated', 'library', 'library>=2'])
	missing := check_dependencies([older, newer, literal, client], [older, newer, literal], [],
		reverse: true
	)
	assert missing.map(it.causing_package) == ['old', 'new']
}
