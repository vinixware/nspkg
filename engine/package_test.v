module engine

import os

fn test_pkginfo_metadata_and_provisions() ! {
	text := os.read_file(os.join_path(@VMODROOT, 'tests', 'fixtures', 'pkginfo'))!
	pkg := parse_pkginfo(text)!
	assert pkg.name == 'widget'
	assert pkg.version == '2:1.2.3-4'
	assert pkg.base == 'widget-base'
	assert pkg.desc == 'A widget'
	assert pkg.isize == 123456
	assert pkg.build_date == 1700000000
	assert pkg.licenses == ['MIT', 'GPL']
	assert pkg.groups == ['tools']
	assert pkg.depends[0].compute_string() == 'libc>=2:2.0'
	assert pkg.optdepends[0].compute_string() == 'viewer: draws images'
	assert pkg.backup[0].name == 'etc/widget.conf'
	assert !pkg.backup[0].has_hash
	assert pkg.xdata[0] == PackageXdata{'pkgtype', 'pkg'}
	assert pkg.satisfies(dep_from_string('widget>=2:1.0'))
	assert pkg.satisfies(dep_from_string('virtual-widget=2:1.2.3-4'))
	assert !pkg.satisfies(dep_from_string('virtual-widget>3:1-1'))
	assert !pkg.satisfies(dep_from_string('missing'))
}

fn test_provisions_try_every_candidate_and_require_equality_versions() {
	mut pkg := Package{ name: 'foo', version: '1-1' }
	pkg.provides = [dep_from_string('virtual'), dep_from_string('virtual=2-1'),
		dep_from_string('foo=2-1'), dep_from_string('bogus>=3-1')]
	assert pkg.satisfies(dep_from_string('virtual>=2'))
	assert pkg.satisfies(dep_from_string('foo=2-1'))
	assert pkg.satisfies(dep_from_string('bogus'))
	assert !pkg.satisfies(dep_from_string('bogus>=1'))
	assert !pkg.satisfies(dep_from_string('virtual>2-1'))
	assert !version_satisfies('1', dep_from_string('foo='))
}

fn test_invalid_pkginfo_and_exact_delimiters() {
	for text in ['pkgname = foo\npkgver = 1\n', 'pkgname = .foo\npkgver = 1-1\n',
		'pkgname = foo\npkgver = 1-1-1\n', 'pkgname = foo\npkgver = 1/2-1\n',
		'pkgname=foo\npkgver = 1-1\n', 'pkgname = foo\npkgver = 1-1\nxdata = invalid\n'] {
		if _ := parse_pkginfo(text) {
			assert false, 'accepted invalid metadata: ${text}'
		}
	}
}

fn test_numeric_metadata_semantics() {
	for text, expected in {
		'0':                    i64(0)
		'001':                  1
		'18446744073709551615': -1
		'9223372036854775808':  i64(-9223372036854775807) - 1
		'+1':                   -1
		'-1':                   -1
		' 1':                   -1
		'1 ':                   -1
		'1_0':                  -1
		'18446744073709551616': -1
		'':                     -1
	} {
		assert metadata_size(text) == expected
	}
	assert metadata_date(' +42') == 42
	assert metadata_date('-42') == -42
	assert metadata_date('42 ') == 0
	assert metadata_date('1_0') == 0
	assert metadata_date('9223372036854775808') == 0
}

fn test_text_metadata_owns_retained_fields_and_diagnostics() ! {
	mut info := 'pkgname = app\npkgver = 1-1\ngroup = users\nfuture = value'.bytes()
	pkg := parse_pkginfo(unsafe { tos(info.data, info.len) })!
	mut desc := '%DESC%\ndescription\n\n%FILES%\nz\na\n\n%FUTURE%\nignored\n\n'.bytes()
	mut repo := Package{ origin: .sync_db }
	repo.parse_db_metadata(unsafe { tos(desc.data, desc.len) })!
	for mut c in info { c = `x` }
	for mut c in desc { c = `y` }
	assert pkg.name == 'app'
	assert pkg.version == '1-1'
	assert pkg.groups == ['users']
	assert pkg.diagnostics == ['unknown package description key: future']
	assert repo.desc == 'description'
	assert repo.files.map(it.name) == ['a', 'z']
	assert repo.diagnostics == ['unknown metadata key: %FUTURE%']
}
