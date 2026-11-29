module nspkg

#flag -lalpm
#include <alpm.h>

// the transitional adapter must remain safe for C package and list consumers.
fn C.alpm_dep_from_string(&u8) &Depend
fn C.alpm_dep_compute_string(&Depend) &u8
fn C.alpm_dep_free(&Depend)

fn test_native_dependency_matches_c() {
	for spec in ['foo', 'foo=1', 'foo>=1', 'foo<=1', 'foo<1', 'foo>1', 'foo>=2:1.0-3: optional feature',
		'foo: ', 'foo: foo>=1', '', '=', 'foo>1<2', 'foo==1', 'foo: reason: more', 'café=1'] {
		dep := dep_from_string(spec)
		old := C.alpm_dep_from_string(spec.str)
		assert dep != unsafe { nil }
		assert old != unsafe { nil }
		assert dep.get_name() == old.get_name()
		assert dep.get_version() == old.get_version()
		assert dep.get_desc() == old.get_desc()
		assert dep.name_hash == old.name_hash
		assert dep.mod == old.mod
		assert (dep.version == unsafe { nil }) == (old.version == unsafe { nil })
		assert (dep.desc == unsafe { nil }) == (old.desc == unsafe { nil })
		old_spelling := C.alpm_dep_compute_string(old)
		assert dep.compute_string() == unsafe { old_spelling.vstring() }
		C.free(old_spelling)
		// each side frees the other's allocation to verify the ownership bridge.
		C.alpm_dep_free(dep)
		old.free()
	}
}
