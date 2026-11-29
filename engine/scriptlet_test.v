module engine

import nspkg.tests.archivefixtures
import nspkg.tests.processfixtures
import nspkg.tests.signaturefixtures
import os

fn test_native_scriptlet_staging_archive_phases_and_literal_arguments() ! {
	$if !linux {
		return
	}
	parent_namespace := os.getenv('ALPM_SCRIPTLET_PARENT_NAMESPACE')
	if parent_namespace == '' {
		assert os.setenv('ALPM_SCRIPTLET_PARENT_NAMESPACE', os.readlink('/proc/self/ns/mnt')!, true) == 0
		defer { assert os.unsetenv('ALPM_SCRIPTLET_PARENT_NAMESPACE') == 0 }
		output := signaturefixtures.command('timeout', ['30s', 'unshare', '--user', '--map-root-user',
			'--mount', os.executable()])!
		assert output.contains('native scriptlet phases and rooted staging verified')
		return
	}
	assert os.readlink('/proc/self/ns/mnt')! != parent_namespace
	assert os.setenv('LC_ALL', 'C', true) == 0
	base := os.join_path(os.vtmp_dir(), 'native-scriptlet-staging-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	runtime := processfixtures.create(os.join_path(base, 'runtime'))!
	root_path := os.join_path(base, 'root')
	runtime.install(root_path)!
	os.mkdir_all(os.join_path(base, 'db'))!
	mut handle := initialize(root_path, os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	mut root := handle.open_root_filesystem()!
	defer { root.close() }
	mut trace := &ScriptletTrace{}
	handle.set_commit_callback(scriptlet_trace, trace)!
	archive := os.join_path(base, 'scriptlet.pkg.tar')
	contents := r'pre_install() { printf "install:%s\n" "$1"; }
post_upgrade() { printf "upgrade:%s:%s\n" "$1" "$2"; }
pre_remove() { printf "failure\n"; return 42; }
'
	archivefixtures.write(archive, [archivefixtures.Entry{ name: '.INSTALL', text: contents }], false)!
	pkg := &Package{ name: 'scriptlet', filename: archive, origin: .file }
	os.mkdir_all(os.join_path(root_path, 'var', 'tmp'))!
	os.symlink('/var/tmp', os.join_path(root_path, 'tmp'))!
	handle.run_package_scriptlet(mut root, pkg, 'post_install', '1-1', none)!
	assert os.ls(os.join_path(root_path, 'var', 'tmp'))!.len == 0
	version := "1-1'; printf injected; #'"
	handle.run_package_scriptlet(mut root, pkg, 'pre_install', version, none)!
	handle.run_package_scriptlet(mut root, pkg, 'post_upgrade', '2-1', '1-1')!
	if _ := handle.run_package_scriptlet(mut root, pkg, 'pre_remove', '1-1', none) {
		assert false
	}
	assert trace.lines == ['install:${version}\n', 'upgrade:2-1:1-1\n', 'failure\n']
	assert os.ls(os.join_path(root_path, 'var', 'tmp'))!.len == 0
	assert !os.exists(os.join_path(root_path, 'sentinel'))
	// a native hook receives argv inside the same root, including both upgrade versions.
	os.cp('/usr/bin/echo', os.join_path(root_path, 'bin', 'echo'))!
	archivefixtures.write(archive, [archivefixtures.Entry{ name: '.NSPKG-HOOK', text: '#!/bin/echo\n' }], false)!
	handle.run_package_scriptlet(mut root, pkg, 'post_upgrade', '2-1', version)!
	assert trace.lines.last().ends_with(' --nspkg-hook post-upgrade scriptlet 2-1 ${version}\n')
	assert os.ls(os.join_path(root_path, 'var', 'tmp'))!.len == 0
	verify_archive_scriptlet_staging_safety(mut handle, base)!
	println('native scriptlet phases and rooted staging verified')
}

fn verify_archive_scriptlet_staging_safety(mut handle Handle, base string) ! {
	archive := os.join_path(base, 'special-scriptlet.pkg.tar')
	stage := os.join_path(base, 'stage')
	os.mkdir(stage)!
	fd := C.open(unsafe { &char(stage.str) }, root_directory_flags())
	assert fd >= 0
	defer { handle.close_process_descriptor(fd) }
	mut pkg := &Package{ filename: archive, origin: .file }
	for entry in [
		archivefixtures.Entry{ name: '.INSTALL', symlink: '../sentinel' },
		archivefixtures.Entry{ name: '.INSTALL', hardlink: '../sentinel' },
		archivefixtures.Entry{ name: '.INSTALL', directory: true },
		archivefixtures.Entry{ name: '.INSTALL', typeflag: `6` },
		archivefixtures.Entry{ name: '.INSTALL', typeflag: `3` },
	] {
		archivefixtures.write(archive, [entry], false)!
		if _ := handle.stage_archive_scriptlet(pkg, fd) {
			assert false
		}
		assert os.ls(stage)!.len == 0
	}
	text := 'pre_install() { :; }\n'
	archivefixtures.write(archive, [archivefixtures.Entry{ name: '.INSTALL', text: text, mode: 0o7777 }], false)!
	moved := stage + '-moved'
	outside := os.join_path(base, 'outside')
	os.mkdir(outside)!
	os.write_file(os.join_path(outside, '.INSTALL'), 'sentinel')!
	os.rename(stage, moved)!
	os.symlink(outside, stage)!
	cwd := os.getwd()
	mask := C.umask(0o077)
	handle.stage_archive_scriptlet(pkg, fd) or {
		C.umask(mask)
		return err
	}
	assert C.umask(mask) == 0o077
	assert os.getwd() == cwd
	assert handle.staged_scriptlet_contents(fd)!.bytestr() == text
	assert os.stat(os.join_path(moved, '.INSTALL'))!.mode & 0o7777 == 0o644
	assert os.read_file(os.join_path(outside, '.INSTALL'))! == 'sentinel'
	os.rm(os.join_path(moved, '.INSTALL'))!
	os.symlink(os.join_path(outside, '.INSTALL'), os.join_path(moved, '.INSTALL'))!
	handle.stage_archive_scriptlet(pkg, fd)!
	if _ := handle.staged_scriptlet_contents(fd) {
		assert false
	}
	assert os.read_file(os.join_path(outside, '.INSTALL'))! == 'sentinel'
}

struct ScriptletTrace {
mut:
	lines []string
}

fn scriptlet_trace(context voidptr, event CommitEvent) {
	mut trace := unsafe { &ScriptletTrace(context) }
	if event.kind == .scriptlet_info { trace.lines << event.line }
}
