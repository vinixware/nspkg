module engine

import os

fn test_sandbox_staging_resumes_and_promotes_fresh_inodes() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-sandbox-stage-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	partial := os.join_path(dir, 'app.pkg.tar.part')
	os.write_file(partial, 'prefix')!
	old := C.open(unsafe { &char(partial.str) }, C.O_WRONLY)
	assert old >= 0
	defer { assert C.close(old) == 0 }
	mut stage := create_sandbox_stage(dir, u32(C.getuid()), u32(C.getgid()))!
	defer { stage.cleanup() or { eprintln(err) } }
	stage.prepare([DownloadRequest{ filename: 'app.pkg.tar', allow_resume: true }])!
	staged_partial := os.join_path(stage.directory, 'app.pkg.tar.part')
	assert os.read_file(staged_partial)! == 'prefix'
	assert !os.exists(partial)
	assert C.write(old, c'ruined', 6) == 6
	assert os.read_file(staged_partial)! == 'prefix'
	complete := os.join_path(stage.directory, 'app.pkg.tar')
	os.mv(staged_partial, complete)!
	os.utime(complete, 1700000000, 1700000000)!
	worker := C.open(unsafe { &char(complete.str) }, C.O_WRONLY)
	assert worker >= 0
	defer { assert C.close(worker) == 0 }
	stage.finalize()!
	cache := os.join_path(dir, 'app.pkg.tar')
	assert os.read_file(cache)! == 'prefix'
	assert os.stat(cache)!.mtime == 1700000000
	assert C.write(worker, c'ruined', 6) == 6
	assert os.read_file(cache)! == 'prefix'
	assert !os.exists(partial)
}

fn test_sandbox_finalization_rejects_links_and_special_files() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-sandbox-links-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	victim := os.join_path(dir, 'victim')
	os.write_file(victim, 'untouched')!
	os.chmod(victim, 0o600)!
	for kind in ['symlink', 'hardlink', 'directory', 'oversized'] {
		mut stage := create_sandbox_stage(dir, u32(C.getuid()), u32(C.getgid()))!
		stage.prepare([DownloadRequest{ filename: 'output', max_size: 4 }])!
		output := os.join_path(stage.directory, 'output')
		match kind {
			'symlink' { os.symlink(victim, output)! }
			'hardlink' {
				assert C.link(unsafe { &char(victim.str) }, unsafe { &char(output.str) }) == 0
			}
			'directory' { os.mkdir(output)! }
			else { os.write_file(output, 'too large')! }
		}
		if _ := stage.finalize() {
			assert false, kind
		}
		assert !os.exists(os.join_path(dir, 'output'))
		assert os.read_file(victim)! == 'untouched'
		assert os.stat(victim)!.mode & 0o777 == 0o600
		if kind == 'directory' { os.rmdir(output)! }
		stage.cleanup()!
	}
}

fn test_sandbox_failure_preserves_existing_partials_and_restores_progress() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-sandbox-partials-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	partial := os.join_path(dir, 'app.part')
	os.write_file(partial, 'prefix')!
	mut stage := create_sandbox_stage(dir, u32(C.getuid()), u32(C.getgid()))!
	defer { stage.cleanup() or { eprintln(err) } }
	if _ := stage.prepare([DownloadRequest{ filename: 'app', max_size: 2 }]) {
		assert false
	}
	assert os.read_file(partial)! == 'prefix'
	stage.finalize()!
	assert os.read_file(partial)! == 'prefix'
}
