module engine

import os

fn test_legacy_validation_marker_survives_local_reason_rewrites() ! {
	base := os.join_path(os.vtmp_dir(), 'legacy-md5-history-${os.getpid()}')
	entry := os.join_path(base, 'local', 'p-1-1')
	os.mkdir_all(entry)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	os.write_file(os.join_path(base, 'local', 'ALPM_DB_VERSION'), '9\n')!
	os.write_file(os.join_path(entry, 'desc'), '%REASON%\n0\n\n%VALIDATION%\nmd5\nsha256\npgp\n\n')!
	mut handle := initialize('/', base)!
	mut db := handle.local_database()!
	mut pkg := db.get_pkg('p') or { return error('missing local package') }
	pkg.load_description()!
	assert pkg.validation == 14
	assert !pkg.diagnostics.any(it.contains('unknown validation type'))
	pkg.set_reason(.depend)!
	handle.release()!
	assert os.read_file(os.join_path(entry, 'desc'))!.contains('%VALIDATION%\nmd5\nsha256\npgp\n\n')
	mut reopened := initialize('/', base)!
	defer { reopened.release() or { eprintln(err) } }
	mut local := reopened.local_database()!
	mut saved := local.get_pkg('p') or { return error('missing saved package') }
	saved.load_description()!
	assert saved.reason == .depend
	assert saved.validation == 14
}

fn test_legacy_md5_lookup_rejects_a_missing_filename_and_preserves_read_errors() ! {
	base := os.join_path(os.vtmp_dir(), 'legacy-md5-boundaries-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut handle := initialize('/', base)!
	defer { handle.release() or { eprintln(err) } }
	mut pkg := &Package{ origin: .sync_db, owner: handle, has_md5sum: true, md5sum: 'd41d8cd98f00b204e9800998ecf8427e' }
	assert handle.check_package_md5sum(pkg) == -1
	assert handle.errno() == .wrong_args
	pkg.filename = 'unreadable'
	pkg.has_filename = true
	path := os.join_path(base, 'unreadable')
	os.write_file(path, 'content')!
	handle.add_string_list(.cache_dirs, base)!
	if C.geteuid() != 0 {
		os.chmod(path, 0)!
		defer { os.chmod(path, 0o600) or { eprintln(err) } }
		assert handle.check_package_md5sum(pkg) == -1
		// the legacy integer API reports an unavailable digest without an errno.
		assert handle.errno() == .ok
	}
}
