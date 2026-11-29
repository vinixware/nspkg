module processfixtures

import nspkg.tests.signaturefixtures
import os

pub struct Runtime {
	base  string
	paths []string
}

pub fn create(base string) !Runtime {
	mut shells := ['/bin/sh']
	for shell in ['/usr/bin/bash', '/bin/bash'] { if os.is_file(shell) { shells << shell } }
	mut paths := shells.clone()
	for shell in shells {
		output := signaturefixtures.command('ldd', [shell])!
		for word in output.fields() {
			if word.starts_with('/') && os.is_file(word) && word !in paths { paths << word }
		}
	}
	for path in paths {
		target := os.join_path(base, path.trim_left('/'))
		os.mkdir_all(os.dir(target))!
		// use fresh fixture inodes before linking them into disposable chroots.
		os.cp(os.real_path(path), target)!
	}
	return Runtime{ base: base, paths: paths }
}

pub fn (runtime Runtime) install(root string) ! {
	for path in runtime.paths {
		target := os.join_path(root, path.trim_left('/'))
		os.mkdir_all(os.dir(target))!
		os.link(os.join_path(runtime.base, path.trim_left('/')), target)!
	}
}
