module coracle

import nspkg as facade
import os

fn test_package_find_preserves_each_owners_error_and_matches_c_strings() ! {
	root := os.join_path(os.vtmp_dir(), 'alpm-package-find-${os.getpid()}')
	os.mkdir_all(os.join_path(root, 'local'))!
	defer { os.rmdir_all(root) or { eprintln(err) } }
	os.write_file(os.join_path(root, 'local', 'ALPM_DB_VERSION'), '9\n')!
	for name in ['alpha', 'beta'] {
		path := os.join_path(root, 'local', '${name}-1-1', 'desc')
		os.mkdir_all(os.dir(path))!
		os.write_file(path, '%NAME%\n${name}\n\n%VERSION%\n1-1\n\n%PROVIDES%\n${name}-virtual=2\n\n')!
	}
	first := initialize('/', root)!
	defer { first.release() or { eprintln(err) } }
	second := initialize('/', root)!
	defer { second.release() or { eprintln(err) } }
	public_first := facade.initialize('/', root)!
	defer { public_first.release() or { eprintln(err) } }
	public_second := facade.initialize('/', root)!
	defer { public_second.release() or { eprintln(err) } }
	first_db := first.get_localdb()!
	second_db := second.get_localdb()!
	public_first_db := public_first.get_localdb()!
	public_second_db := public_second.get_localdb()!
	alpha := first_db.get_pkg('alpha') or { return error('missing C alpha') }
	beta := second_db.get_pkg('beta') or { return error('missing C beta') }
	public_alpha := public_first_db.get_pkg('alpha') or { return error('missing native alpha') }
	public_beta := public_second_db.get_pkg('beta') or { return error('missing native beta') }
	mut list := &List(unsafe { nil })
	mut public_list := &facade.List(unsafe { nil })
	defer { list.free() }
	defer { public_list.free() }
	for item in [voidptr(unsafe { nil }), voidptr(alpha), voidptr(unsafe { nil }), voidptr(beta),
		voidptr(alpha)] {
		assert (&list).append(item) != unsafe { nil }
	}
	for item in [voidptr(unsafe { nil }), voidptr(public_alpha), voidptr(unsafe { nil }),
		voidptr(public_beta), voidptr(public_alpha)] {
		assert (&public_list).append(item) != unsafe { nil }
	}
	mut mismatches := []string{}
	for empty in [false, true] {
		for prior in 0 .. 4 {
			for needle in ['', 'alpha', 'beta', 'absent', 'Alpha', 'alpha\x00suffix', 'beta\x00suffix',
				'\x00alpha', 'absent\x00alpha'] {
				first.option_get_root()
				second.option_get_root()
				public_first.option_get_root()
				public_second.option_get_root()
				if prior & 1 != 0 {
					if _ := first.register_syncdb('', 0) {
						assert false
					}
					if _ := public_first.register_syncdb('', 0) {
						assert false
					}
				}
				if prior & 2 != 0 {
					if _ := second.register_syncdb('', 0) {
						assert false
					}
					if _ := public_second.register_syncdb('', 0) {
						assert false
					}
				}
				haystack := if empty { &List(unsafe { nil }) } else { list }
				public_haystack := if empty { &facade.List(unsafe { nil }) } else { public_list }
				mut expected := 0
				if result := haystack.pkg_find(needle) {
					expected = if voidptr(result) == voidptr(alpha) { 1 } else { 2 }
					assert voidptr(result) == voidptr(alpha) || voidptr(result) == voidptr(beta)
				}
				mut actual := 0
				if result := public_haystack.pkg_find(needle) {
					actual = if voidptr(result) == voidptr(public_alpha) { 1 } else { 2 }
					assert voidptr(result) == voidptr(public_alpha) || voidptr(result) == voidptr(public_beta)
				}
				// package.c compares stored names directly, without CHECK_HANDLE getters.
				expected_errors := [int(first.errno()), int(second.errno())]
				actual_errors := [int(public_first.errno()), int(public_second.errno())]
				assert expected_errors == [if prior & 1 != 0 { 6 } else { 0 },
					if prior & 2 != 0 { 6 } else { 0 }]
				if actual != expected || actual_errors != expected_errors {
					mismatches << '${empty}/${prior}/${needle.bytes()}: ${actual}:${actual_errors} != ${expected}:${expected_errors}'
				}
			}
		}
	}
	assert mismatches.len == 0, mismatches[..int_min(8, mismatches.len)].join('\n')
	assert voidptr(public_first.find_local_pkg('alpha\x00suffix') or { return error('missing native helper result') }) == voidptr(public_alpha)
	assert voidptr(first.find_local_pkg('alpha\x00suffix') or { return error('missing C helper result') }) == voidptr(alpha)
	compare_package_satisfaction(first, second, public_first, public_second, alpha, beta,
		public_alpha, public_beta)!
}

fn compare_package_satisfaction(first &Handle, second &Handle, public_first &facade.Handle,
	public_second &facade.Handle, alpha &Package, beta &Package, public_alpha &facade.Package,
	public_beta &facade.Package) ! {
	list := unsafe { (&List(nil)).add(alpha).add(beta) }
	public_list := unsafe { (&facade.List(nil)).add(public_alpha).add(public_beta) }
	defer { list.free() }
	defer { public_list.free() }
	for prior in 0 .. 4 {
		for query in ['alpha', 'alpha>=1', 'alpha<1', 'beta', 'beta>=1', 'alpha-virtual',
			'alpha-virtual>=2', 'alpha-virtual>2', 'beta-virtual=2', 'missing', 'alpha\x00suffix'] {
			dep := dep_from_string(query)
			public_dep := facade.dep_from_string(query)
			defer { dep.free() }
			defer { public_dep.free() }
			for mode in ['literal', 'provider', 'list'] {
				first.option_get_root()
				second.option_get_root()
				public_first.option_get_root()
				public_second.option_get_root()
				if prior & 1 != 0 {
					if _ := first.register_syncdb('', 0) {
						assert false
					}
					if _ := public_first.register_syncdb('', 0) {
						assert false
					}
				}
				if prior & 2 != 0 {
					if _ := second.register_syncdb('', 0) {
						assert false
					}
					if _ := public_second.register_syncdb('', 0) {
						assert false
					}
				}
				if mode == 'list' {
					mut expected := 0
					if found := list.find_satisfier(query) {
						expected = if voidptr(found) == voidptr(alpha) { 1 } else { 2 }
						assert voidptr(found) == voidptr(alpha) || voidptr(found) == voidptr(beta)
					}
					mut actual := 0
					if found := public_list.find_satisfier(query) {
						actual = if voidptr(found) == voidptr(public_alpha) { 1 } else { 2 }
						assert voidptr(found) == voidptr(public_alpha) || voidptr(found) == voidptr(public_beta)
					}
					assert actual == expected, '${prior}/${query}/${mode}'
				} else {
					expected := if mode == 'literal' {
						alpha.satisfies(dep)
					} else {
						beta.satisfies(dep)
					}
					actual := if mode == 'literal' {
						public_alpha.satisfies(public_dep)
					} else {
						public_beta.satisfies(public_dep)
					}
					assert actual == expected, '${prior}/${query}/${mode}'
				}
				assert [int(public_first.errno()), int(public_second.errno())] == [
					int(first.errno()),
					int(second.errno()),
				], '${prior}/${query}/${mode}'
			}
		}
	}
	// A frontend can edit the provision records it already borrowed.
	assert list.find_satisfier('alpha-virtual>=2') != none
	assert public_list.find_satisfier('alpha-virtual>=2') != none
	mut provision := alpha.get_provides().get_depend() or { return error('missing C provision') }
	mut public_provision := public_alpha.get_provides().get_depend() or { return error('missing native provision') }
	provision.mod = .any
	public_provision.mod = .any
	assert list.find_satisfier('alpha-virtual>=2') == none
	assert public_list.find_satisfier('alpha-virtual>=2') == none
	assert list.find_satisfier('alpha-virtual') != none
	assert public_list.find_satisfier('alpha-virtual') != none
}
