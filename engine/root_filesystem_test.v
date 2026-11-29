module engine

import os

fn test_root_filesystem_follows_directory_links_without_escaping_root() ! {
	base := os.join_path(os.vtmp_dir(), 'native-root-files-${os.getpid()}')
	dir := os.join_path(base, 'root')
	os.mkdir_all(os.join_path(dir, 'usr', 'lib'))!
	os.mkdir_all(os.join_path(base, 'db'))!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	file := os.join_path(dir, 'usr', 'lib', 'file')
	os.write_file(file, 'inside')!
	os.symlink('/usr/lib', os.join_path(dir, 'lib'))!
	os.symlink('usr/lib', os.join_path(dir, 'relative'))!
	os.symlink('../lib', os.join_path(dir, 'usr', 'alias'))!
	os.symlink('file', os.join_path(dir, 'usr', 'lib', 'leaf'))!
	os.symlink('cycle', os.join_path(dir, 'cycle'))!
	mut handle := initialize(dir, os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	mut root := handle.open_root_filesystem()!
	defer { root.close() }
	for path in ['lib/file', 'relative/file', 'usr/alias/file', 'usr/./lib/file', 'usr//lib///file',
		'lib/leaf'] {
		assert root.md5sum(path)! == compute_md5sum(file) or { '' }
	}
	assert root.stat('lib/leaf', false)!.info.mode & 0o170000 == 0o120000
	assert root.stat('lib/leaf', true)!.info.mode & 0o170000 == 0o100000
	if _ := root.stat('cycle/file', false) {
		assert false
	}
	for path in ['../outside', '/usr/lib/file', '.', './', 'usr/../../outside', 'usr//../file',
		'.///./', 'bad\x00name'] {
		if _ := root.resolve(path, false) {
			assert false, path
		}
	}
	outside := os.join_path(base, 'outside')
	os.mkdir(outside)!
	os.write_file(os.join_path(outside, 'sentinel'), 'outside')!
	os.symlink(outside, os.join_path(dir, 'escape'))!
	assert !root.stat('escape/sentinel', false)!.present
	assert os.read_file(os.join_path(outside, 'sentinel'))! == 'outside'
	root.rename('lib/file', 'relative/renamed')!
	assert os.read_file(os.join_path(dir, 'usr', 'lib', 'renamed'))! == 'inside'
	root.unlink('usr/lib/renamed', false)!
	assert !os.exists(file)
	root.unlink('lib/', false)!
	assert !os.is_link(os.join_path(dir, 'lib'))
	assert os.is_dir(os.join_path(dir, 'usr', 'lib'))
}

fn test_root_paths_keep_the_opened_directory_when_a_parent_link_changes() ! {
	base := os.join_path(os.vtmp_dir(), 'native-root-pinned-${os.getpid()}')
	dir := os.join_path(base, 'root')
	for path in ['a', 'b', 'db'] { os.mkdir_all(os.join_path(dir, path))! }
	defer { os.rmdir_all(base) or { eprintln(err) } }
	os.write_file(os.join_path(dir, 'a', 'file'), 'a')!
	os.write_file(os.join_path(dir, 'b', 'file'), 'b')!
	os.symlink('a', os.join_path(dir, 'link'))!
	mut handle := initialize(dir, os.join_path(dir, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	mut root := handle.open_root_filesystem()!
	defer { root.close() }
	mut path := root.resolve('link/file', false)!
	defer { path.close() }
	os.rm(os.join_path(dir, 'link'))!
	os.symlink('b', os.join_path(dir, 'link'))!
	assert C.unlinkat(path.fd, unsafe { &char(path.name.str) }, 0) == 0
	assert !os.exists(os.join_path(dir, 'a', 'file'))
	assert os.read_file(os.join_path(dir, 'b', 'file'))! == 'b'
}

fn test_package_root_accepts_descriptor_zero() ! {
	base := os.join_path(os.vtmp_dir(), 'native-root-fd-zero-${os.getpid()}')
	os.mkdir_all(os.join_path(base, 'root'))!
	os.mkdir_all(os.join_path(base, 'db'))!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	os.write_file(os.join_path(base, 'root', 'file'), 'content')!
	mut handle := initialize(os.join_path(base, 'root'), os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	child := C.fork()
	assert child >= 0
	if child == 0 {
		if C.close(0) != 0 { C._exit(2) }
		mut root := handle.open_root_filesystem() or {
			C._exit(3)
			return
		}
		if root.fd != 0 { C._exit(4) }
		root.unlink('file', false) or { C._exit(5) }
		root.close()
		C._exit(0)
	}
	mut status := i32(0)
	for {
		if C.v_alpm_wait_child(child, &status, 0) >= 0 { break }
		if C.errno != C.EINTR { return os.last_error() }
	}
	assert C.v_alpm_exit_status(status) == 0
	assert !os.exists(os.join_path(base, 'root', 'file'))
}
