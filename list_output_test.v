module nspkg

import os

// a successful C call can leave a list output untouched when it has no results.
fn test_empty_list_outputs_are_null() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-empty-list-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'local'))!
	os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	db := handle.get_localdb()!
	db.set_usage(.sync)!
	no_needles := &List(unsafe { nil })
	assert db.search(no_needles)! == unsafe { nil }
	mut byte := u8(0)
	assert handle.extract_keyid('empty', &byte, 0)! == unsafe { nil }
	handle.trans_init(.nolock)!
	defer { handle.trans_release() or { eprintln(err) } }
	assert handle.trans_prepare()! == unsafe { nil }
}
