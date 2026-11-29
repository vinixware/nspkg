module main

import nspkg.engine
import os

fn command(args []string) ! {
	mut process := os.new_process(args[0])
	process.set_args(args[1..])
	process.set_redirect_stdio()
	process.run()
	defer { process.close() }
	output := process.stdout_slurp()
	diagnostic := process.stderr_slurp()
	process.wait()
	if process.code != 0 { return error('${args[0]} failed: ${diagnostic}${output}') }
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	if os.args.len != 3 { return error('expected base and parent mount namespace') }
	if os.readlink('/proc/self/ns/mnt')! == os.args[2] {
		return error('requires a private mount namespace')
	}
	command(['mount', '--make-rprivate', '/'])!
	base := os.args[1]
	for readonly in [true, false] {
		root := os.join_path(base, readonly.str(), 'root')
		dbpath := os.join_path(base, readonly.str(), 'db')
		mountpoint := os.join_path(root, 'payload')
		entry := os.join_path(dbpath, 'local', 'app-1-1')
		os.mkdir_all(mountpoint)!
		os.mkdir_all(entry)!
		os.write_file(os.join_path(dbpath, 'local', 'ALPM_DB_VERSION'), '9\n')!
		os.write_file(os.join_path(entry, 'desc'), '%DESC%\nApp\n\n')!
		os.write_file(os.join_path(entry, 'files'), if readonly {
			'%FILES%\npayload/file\n\n'
		} else {
			'%FILES%\npayload/\n\n'
		})!
		if readonly {
			os.write_file(os.join_path(mountpoint, 'file'), 'retained')!
			command(['mount', '--bind', mountpoint, mountpoint])!
			command(['mount', '-o', 'remount,bind,ro', mountpoint])!
		} else {
			command(['mount', '-t', 'tmpfs', '-o', 'size=1m', 'tmpfs', mountpoint])!
		}
		mut handle := engine.initialize(root, dbpath)!
		defer { handle.release() or { eprintln(err) } }
		mut db := handle.local_database()!
		pkg := db.get_pkg('app') or { return error('missing package') }
		handle.start_transaction(.no_hooks | .no_scriptlet)!
		defer { handle.release_transaction() or { eprintln(err) } }
		handle.remove_package(pkg)!
		assert handle.prepare_transaction()!.success
		if readonly {
			if _ := handle.commit_transaction() {
				return error('read-only filesystem removal succeeded')
			}
			assert handle.errno() == .pkg_cant_remove
			assert os.read_file(os.join_path(mountpoint, 'file'))! == 'retained'
			assert db.get_pkg('app') != none
		} else {
			handle.commit_transaction()!
			assert os.is_dir(mountpoint)
			assert db.get_pkg('app') == none
		}
		command(['umount', mountpoint])!
	}
	println('native mountpoint and read-only removal verified')
}
