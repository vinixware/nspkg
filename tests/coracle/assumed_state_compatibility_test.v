module coracle

import nspkg as facade
import os

fn replace_assumed_state(reference &Handle, public &facade.Handle, values []string) {
	mut input := &List(unsafe { nil })
	mut public_input := &facade.List(unsafe { nil })
	mut dependencies := []&Depend{}
	mut public_dependencies := []&facade.Depend{}
	defer {
		input.free()
		public_input.free()
		for dep in dependencies { dep.free() }
		for dep in public_dependencies { dep.free() }
	}
	for value in values {
		dep := dep_from_string(value)
		public_dep := facade.dep_from_string(value)
		assert dep != unsafe { nil } && public_dep != unsafe { nil }
		dependencies << dep
		public_dependencies << public_dep
		assert (&input).append(dep) != unsafe { nil }
		assert (&public_input).append(public_dep) != unsafe { nil }
	}
	if _ := reference.register_syncdb('', 0) {
		assert false
	}
	if _ := public.register_syncdb('', 0) {
		assert false
	}
	mut expected_code := -1
	reference.option_set_assumeinstalled(input) or { expected_code = err.code() }
	mut actual_code := -1
	public.option_set_assumeinstalled(public_input) or { actual_code = err.code() }
	assert actual_code == expected_code, values.str()
	assert int(public.errno()) == int(reference.errno()), values.str()
	mut accepted := []string{}
	for dep in dependencies {
		if dep.mod !in [.any, .equal] { break }
		accepted << dep.compute_string()
	}
	mut reference_values := option_get_assume_installed(reference) or { unsafe { &List(nil) } }
	assert reference_values.depends().map(it.compute_string()) == accepted
	// callers may free every input immediately; the option owns independent copies.
}

fn compare_assumed_state(reference &Handle, public &facade.Handle) {
	mut expected := option_get_assume_installed(reference) or { unsafe { &List(nil) } }
	mut actual := facade.option_get_assume_installed(public) or { unsafe { &facade.List(nil) } }
	assert int(public.errno()) == int(reference.errno())
	a := actual.depends()
	b := expected.depends()
	assert a.map(it.compute_string()) == b.map(it.compute_string())
	for index, dep in a {
		other := b[index]
		assert int(dep.mod) == int(other.mod)
		assert dep.name_hash == other.name_hash
		assert (dep.version == unsafe { nil }) == (other.version == unsafe { nil })
		assert (dep.desc == unsafe { nil }) == (other.desc == unsafe { nil })
	}
}

fn test_assumed_dependencies_copy_replace_and_remove_like_c() ! {
	root := os.join_path(os.vtmp_dir(), 'alpm-assumed-state-${os.getpid()}')
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or { eprintln(err) } }
	reference := initialize('/', root)!
	defer { reference.release() or { eprintln(err) } }
	public := facade.initialize('/', root)!
	defer { public.release() or { eprintln(err) } }
	compare_assumed_state(reference, public)
	for values in [
		[]string{},
		['one', 'two=2'],
		['one', 'bad>=2', 'two=2'],
		['bad>1', 'one'],
		['one', 'one', 'two=2', 'two=2: description'],
		['', 'empty=', 'described: text', 'two=2: ', 'one\x00suffix'],
	] {
		replace_assumed_state(reference, public, ['stale=4'])
		replace_assumed_state(reference, public, values)
		compare_assumed_state(reference, public)
		for query in ['one', 'one>=9', 'two>=2', 'two=2: other', 'two=2', 'absent', 'empty=', '',
			'described: ignored'] {
			dep := dep_from_string(query)
			public_dep := facade.dep_from_string(query)
			defer { dep.free() }
			defer { public_dep.free() }
			if _ := reference.register_syncdb('', 0) {
				assert false
			}
			if _ := public.register_syncdb('', 0) {
				assert false
			}
			reference.option_remove_assumeinstalled(dep)!
			public.option_remove_assumeinstalled(public_dep)!
			assert int(public.errno()) == int(reference.errno()), query
			compare_assumed_state(reference, public)
		}
	}
	replace_assumed_state(reference, public, [])
	assert option_get_assume_installed(reference) == none
	assert facade.option_get_assume_installed(public) == none
}
