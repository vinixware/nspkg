module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import os

fn test_native_sync_database_matches_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-sync-parity-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	for compressed in [false, true] {
		for checksum in ['abc123', ''] {
			path := os.join_path(dir, 'sync', 'core.db')
			archivefixtures.write(path, [
				archivefixtures.Entry{ name: 'foo-1-2/desc', text: '%NAME%\nfoo\n\n%VERSION%\n1-2\n\n%DESC%\nA foo\n\n%FILENAME%\nfoo-1-2-any.pkg.tar.zst\n\n%CSIZE%\n1234\n\n%ISIZE%\n5678\n\n%SHA256SUM%\n${checksum}\n\n%PGPSIG%\nYWJj\n\n' },
				archivefixtures.Entry{ name: 'foo-1-2/depends', text: '%DEPENDS%\nbar>=1\n\n%PROVIDES%\nvirtual-foo=1\n\n' },
				archivefixtures.Entry{ name: 'foo-1-2/files', text: '%FILES%\nusr/bin/foo\netc/foo.conf\n\n' },
			], compressed)!
			native := engine.read_sync_database(path, 'core')!
			pkg := native.get_pkg('foo') or { return error('missing native sync package') }
			handle := initialize('/', dir)!
			db := handle.register_syncdb('core', 0)!
			old := db.get_pkg('foo') or { return error('missing C sync package') }
			assert pkg.name == old.get_name()
			assert pkg.version == old.get_version()
			assert pkg.desc == old.get_desc()
			assert pkg.filename == old.get_filename()
			assert pkg.size == old.get_size()
			assert pkg.isize == old.get_isize()
			assert pkg.sha256sum == old.get_sha256_sum()
			assert pkg.base64_sig == old.get_base64_sig()
			assert int(pkg.validation) == int(old.get_validation())
			assert pkg.files.map(it.name) == old.get_files().names()
			assert pkg.depends.map(it.compute_string()) == old.get_depends().depends().map(it.compute_string())
			assert pkg.provides.map(it.compute_string()) == old.get_provides().depends().map(it.compute_string())
			handle.release()!
		}
	}
}

fn test_sync_metadata_lists_append_across_allocation_boundaries() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-sync-lists-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	keys := ['%GROUPS%', '%LICENSE%', '%DEPENDS%', '%OPTDEPENDS%', '%MAKEDEPENDS%', '%CHECKDEPENDS%',
		'%CONFLICTS%', '%PROVIDES%', '%REPLACES%']
	for compressed in [false, true] {
		for count in [0, 1, 2, 3, 7, 8, 9, 17] {
			values := []string{len: count, init: 'entry${index}>=1: optional'}
			mut text := ''
			for key in keys {
				text += key + '\n' + values.join('\n') + if count > 0 { '\n\n' } else { '\n' }
				text += key + '\nlast>=2: final\n\n' + key + '\n\n'
			}
			path := os.join_path(dir, 'sync/core.db')
			archivefixtures.write(path, [archivefixtures.Entry{ name: 'app-1-1/desc', text: text }], compressed)!
			native := engine.read_sync_database(path, 'core')!
			pkg := native.get_pkg('app') or { return error('missing native sync package') }
			handle := initialize('/', dir)!
			defer { handle.release() or { eprintln(err) } }
			db := handle.register_syncdb('core', 0)!
			old := db.get_pkg('app') or { return error('missing C sync package') }
			public_handle := facade.initialize('/', dir)!
			defer { public_handle.release() or { eprintln(err) } }
			public_db := public_handle.register_syncdb('core', 0)!
			public_pkg := public_db.get_pkg('app') or { return error('missing public sync package') }
			expected := [old.get_groups().strs(), old.get_licenses().strs(),
				old.get_depends().depends().map(it.compute_string()),
				old.get_opt_depends().depends().map(it.compute_string()),
				old.get_make_depends().depends().map(it.compute_string()),
				old.get_check_depends().depends().map(it.compute_string()),
				old.get_conflicts().depends().map(it.compute_string()),
				old.get_provides().depends().map(it.compute_string()),
				old.get_replaces().depends().map(it.compute_string())]
			actual := [pkg.groups.clone(), pkg.licenses.clone(), pkg.depends.map(it.compute_string()),
				pkg.optdepends.map(it.compute_string()), pkg.makedepends.map(it.compute_string()),
				pkg.checkdepends.map(it.compute_string()), pkg.conflicts.map(it.compute_string()),
				pkg.provides.map(it.compute_string()), pkg.replaces.map(it.compute_string())]
			public_result := [public_pkg.get_groups().strs(), public_pkg.get_licenses().strs(),
				public_pkg.get_depends().depends().map(it.compute_string()),
				public_pkg.get_opt_depends().depends().map(it.compute_string()),
				public_pkg.get_make_depends().depends().map(it.compute_string()),
				public_pkg.get_check_depends().depends().map(it.compute_string()),
				public_pkg.get_conflicts().depends().map(it.compute_string()),
				public_pkg.get_provides().depends().map(it.compute_string()),
				public_pkg.get_replaces().depends().map(it.compute_string())]
			assert actual == expected, '${compressed}/${count}'
			assert public_result == expected, '${compressed}/${count}'
		}
	}
}
