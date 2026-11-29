module engine

fn test_dependency_constraints_and_descriptions() {
	for spec in ['foo', 'foo=1', 'foo>=1', 'foo<=1', 'foo>1', 'foo<1', 'foo>=2:1.0-3: enables foo',
		'foo: ', 'foo: version >=1', '', '='] {
		assert dep_from_string(spec).compute_string() == spec
	}
	dep := dep_from_string('foo>=2:1.0-3: enables foo')
	assert dep.name() == 'foo'
	assert dep.version() == '2:1.0-3'
	assert dep.desc() == 'enables foo'
	assert dep.mod == .at_least
	assert dep.has_desc()
	assert !dep_from_string('foo').has_desc()
	assert dep_from_string('foo: ').has_desc()
	assert dep_from_string('foo>1<2').name() == 'foo>1'
	assert dep_from_string('foo>1<2').mod == .less_than
}

fn test_c_dependency_boundary() {
	assert dep_from_string('foo\x00>=2').compute_string() == 'foo'
}

fn test_dependency_fields_survive_input_reuse() {
	for spec in ['foo', 'foo>=2:1.0-3: enables foo'] {
		mut block := spec.bytes()
		dep := dep_from_string(unsafe { tos(&u8(block.data), block.len) })
		for mut byte in block { byte = `x` }
		gc_collect()
		assert dep.compute_string() == spec
	}
}

fn dependency_description_view() string {
	return dep_from_string('view>=1.2: retained description').desc()
}

fn dependency_version_view() string {
	return dep_from_string('view>=1.2: retained description').version()
}

fn test_dependency_views_are_terminated_and_retain_storage() {
	dep := dep_from_string('foo>=2:1.0-3: enables foo')
	for field in [dep.name(), dep.version(), dep.desc()] {
		assert unsafe { cstring_to_vstring(field.str) } == field
	}
	description := dependency_description_view()
	version := dependency_version_view()
	gc_collect()
	assert description == 'retained description'
	assert version == '1.2'
}

fn test_dependency_clone_preserves_explicit_fields() {
	dep := dependency_from_fields('foo', '1.2', 'hidden description', .any, false)
	copy := dep.clone()
	assert copy.name() == 'foo'
	assert copy.version() == '1.2'
	assert copy.desc() == 'hidden description'
	assert !copy.has_desc()
	assert copy.compute_string() == 'foo'
	constrained := Dependency{ ...copy, mod: .at_least }
	assert constrained.compute_string() == 'foo>=1.2'
	empty := Dependency{}
	assert empty.name() == ''
	assert empty.version() == ''
	assert empty.desc() == ''
	assert !empty.has_desc()
	assert empty.compute_string() == ''
}
