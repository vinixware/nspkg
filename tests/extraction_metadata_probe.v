module main

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import nspkg.tests.coracle as reference
import nspkg.tests.localefixtures
import os

#include "@DIR/reference_log.h"
#include <dlfcn.h>
#include <locale.h>
#include <libintl.h>
#include <sys/stat.h>
#flag linux -ldl
#flag linux -Wl,--export-dynamic-symbol=fchmod
#flag linux -Wl,--export-dynamic-symbol=chmod
#flag linux -Wl,--export-dynamic-symbol=fchmodat
#flag linux -Wl,--export-dynamic-symbol=futimens
#flag linux -Wl,--export-dynamic-symbol=utimensat
#flag linux -Wl,--export-dynamic-symbol=fchown

fn C.dlsym(voidptr, &char) voidptr
fn C.fchmod(i32, u32) i32
fn C.fchown(i32, u32, u32) i32
fn C.chmod(const_path &char, u32) i32
fn C.fchmodat(i32, const_path &char, u32, i32) i32
fn C.futimens(i32, const_times &C.timespec) i32
fn C.utimensat(i32, const_path &char, const_times &C.timespec, i32) i32
fn C.setlocale(i32, &char) &char
fn C.bindtextdomain(const_domain &char, const_directory &char) &char

type MetaChmod = fn (i32, u32) i32
type MetaChown = fn (i32, u32, u32) i32
type MetaPathChmod = fn (const_path &char, u32) i32
type MetaAtChmod = fn (i32, const_path &char, u32, i32) i32
type MetaTimes = fn (i32, const_times &C.timespec) i32
type MetaAtTimes = fn (i32, const_path &char, const_times &C.timespec, i32) i32
type MetaLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, MetaLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

struct MetadataFault {
mut:
	base        string
	permissions bool
	times       bool
	mode_calls  int
	time_calls  int
	fds         int
	owner_once  bool
	owner_calls int
	no_space    bool
	owner_swap  bool
}

const metadata_fault = &MetadataFault{}

fn metadata_path(path string) bool {
	mut actual := path
	if path.starts_with('/proc/self/fd/') {
		tail := path['/proc/self/fd/'.len..]
		fd := tail.all_before('/')
		prefix := os.readlink('/proc/self/fd/' + fd) or { return false }
		actual = prefix + if tail.contains('/') { '/' + tail.all_after('/') } else { '' }
	}
	return metadata_fault.base != '' && actual.starts_with(metadata_fault.base + '/')
		&& (actual.trim_right('/').ends_with('/payload') || actual.ends_with('/payload.pacnew') || actual.ends_with('/install'))
}

fn metadata_fd(fd i32) bool {
	return metadata_path(os.readlink('/proc/self/fd/${fd}') or { return false })
}

fn metadata_mode_failure(target bool, mode u32) bool {
	if !target || !metadata_fault.permissions || mode in [u32(0o600), 0o700] { return false }
	mut state := unsafe { metadata_fault }
	state.mode_calls++
	C.errno = if metadata_fault.no_space { C.ENOSPC } else { C.EPERM }
	return true
}

fn metadata_time_failure(target bool) bool {
	if !target || !metadata_fault.times { return false }
	mut state := unsafe { metadata_fault }
	state.time_calls++
	C.errno = if metadata_fault.no_space { C.ENOSPC } else { C.EPERM }
	return true
}

@[export: 'fchmod']
fn metadata_fchmod(fd i32, mode u32) i32 {
	if metadata_mode_failure(metadata_fd(fd), mode) { return -1 }
	real := unsafe { MetaChmod(C.dlsym(voidptr(C.RTLD_NEXT), c'fchmod')) }
	return real(fd, mode)
}

@[export: 'fchown']
fn metadata_fchown(fd i32, uid u32, gid u32) i32 {
	if metadata_fault.owner_once && metadata_fd(fd) {
		mut state := unsafe { metadata_fault }
		state.owner_once = false
		state.owner_calls++
		if state.owner_swap {
			os.rename(os.join_path(state.base, 'root/payload'), os.join_path(state.base, 'root/held')) or { panic(err) }
			os.link(os.join_path(state.base, 'outside'), os.join_path(state.base, 'root/payload')) or { panic(err) }
		}
		C.errno = C.EPERM
		return -1
	}
	real := unsafe { MetaChown(C.dlsym(voidptr(C.RTLD_NEXT), c'fchown')) }
	return real(fd, uid, gid)
}

@[export: 'chmod']
fn metadata_chmod(path &char, mode u32) i32 {
	if metadata_mode_failure(metadata_path(unsafe { tos_clone(path) }), mode) { return -1 }
	real := unsafe { MetaPathChmod(C.dlsym(voidptr(C.RTLD_NEXT), c'chmod')) }
	return real(path, mode)
}

@[export: 'fchmodat']
fn metadata_fchmodat(fd i32, path &char, mode u32, flags i32) i32 {
	if metadata_mode_failure(metadata_path(unsafe { tos_clone(path) }), mode) { return -1 }
	real := unsafe { MetaAtChmod(C.dlsym(voidptr(C.RTLD_NEXT), c'fchmodat')) }
	return real(fd, path, mode, flags)
}

@[export: 'futimens']
fn metadata_futimens(fd i32, times &C.timespec) i32 {
	if metadata_time_failure(metadata_fd(fd)) { return -1 }
	real := unsafe { MetaTimes(C.dlsym(voidptr(C.RTLD_NEXT), c'futimens')) }
	return real(fd, times)
}

@[export: 'utimensat']
fn metadata_utimensat(fd i32, path &char, times &C.timespec, flags i32) i32 {
	if metadata_time_failure(metadata_path(unsafe { tos_clone(path) })) { return -1 }
	real := unsafe { MetaAtTimes(C.dlsym(voidptr(C.RTLD_NEXT), c'utimensat')) }
	return real(fd, path, times, flags)
}

struct MetadataCase {
	name        string
	uid         u32
	gid         u32
	mode        u32    = 0o755
	kind        string = 'file'
	attrs       []string
	permissions bool
	times       bool
	owner_once  bool
	no_space    bool
	owner_swap  bool
}

struct MetadataResult {
mut:
	success bool
	code    int
	logs    []string
	states  []int
	mode    u32
	uid     u32
	gid     u32
	mtime   i64
}

struct MetadataTrace {
	base    string
	reenter bool
	old     &reference.Handle = unsafe { nil }
	public  &facade.Handle    = unsafe { nil }
mut:
	native &engine.Handle = unsafe { nil }
	result MetadataResult
}

fn (trace &MetadataTrace) state() int {
	if trace.old != unsafe { nil } { return int(trace.old.errno()) }
	if trace.public != unsafe { nil } { return int(trace.public.errno()) }
	return int(trace.native.errno())
}

fn (mut trace MetadataTrace) log(level u32, message string) {
	if level !in [u32(1), 2] { return }
	trace.result.logs << '${level}:' + message.replace(trace.base, 'BASE')
	trace.result.states << trace.state()
	if !trace.reenter { return }
	if trace.old != unsafe { nil } {
		trace.old.register_syncdb('', 0) or { return }
	} else if trace.public != unsafe { nil } {
		trace.public.register_syncdb('', 0) or { return }
	} else {
		trace.native.register_syncdb('', 0) or { return }
	}
}

fn metadata_reference_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &MetadataTrace(context) }
	trace.log(level, unsafe { tos_clone(message) })
}

fn metadata_public_log(context voidptr, level facade.LogLevel, message &u8) {
	metadata_reference_log(context, u32(level), message)
}

fn metadata_core_log(context voidptr, level engine.LogLevel, message string) {
	mut trace := unsafe { &MetadataTrace(context) }
	trace.log(u32(level), message)
}

fn metadata_pax(name string, value string) string {
	text := '${name}=${value}\n'
	mut size := text.len + 2
	for {
		actual := text.len + size.str().len + 1
		if actual == size { return '${size} ${text}' }
		size = actual
	}
	return ''
}

fn metadata_fixture(base string, sample MetadataCase) ! {
	os.mkdir_all(os.join_path(base, 'root'))!
	os.mkdir_all(os.join_path(base, 'db/local'))!
	os.mkdir_all(os.join_path(base, 'cache'))!
	os.write_file(os.join_path(base, 'db/local/ALPM_DB_VERSION'), '9\n')!
	if sample.kind == 'pacnew' {
		os.write_file(os.join_path(base, 'root/payload'), 'kept')!
		old := os.join_path(base, 'db/local/app-0-1')
		os.mkdir(old)!
		os.write_file(os.join_path(old, 'desc'), '%NAME%\napp\n\n%VERSION%\n0-1\n\n')!
		os.write_file(os.join_path(old, 'files'), '%FILES%\npayload\n\n')!
	}
	mut entries := [archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = app\npkgver = 1-1\nsize = 1\n' }]
	if sample.attrs.len > 0 {
		mut pax := ''
		for name in sample.attrs { pax += metadata_pax('SCHILY.xattr.' + name, 'v') }
		entries << archivefixtures.Entry{ name: 'PaxHeader', typeflag: `x`, text: pax }
	}
	name := if sample.kind == 'directory' {
		'payload/'
	} else if sample.kind == 'database' {
		'.INSTALL'
	} else {
		'payload'
	}
	entries << archivefixtures.Entry{
		name:      name
		text:      if sample.kind in ['directory', 'symlink', 'fifo'] { '' } else { 'x' }
		directory: sample.kind == 'directory'
		symlink:   if sample.kind == 'symlink' { 'target' } else { '' }
		typeflag:  if sample.kind == 'fifo' { `6` } else { 0 }
		mode:      sample.mode
		uid:       if sample.uid == 0 { u32(C.geteuid()) } else { sample.uid }
		gid:       if sample.gid == 0 { u32(C.getegid()) } else { sample.gid }
		mtime:     12345
	}
	archivefixtures.write(os.join_path(base, 'app.pkg.tar'), entries, false)!
}

fn metadata_arm(base string, sample MetadataCase) {
	mut state := unsafe { metadata_fault }
	state.base = base
	state.permissions = sample.permissions
	state.times = sample.times
	state.mode_calls = 0
	state.time_calls = 0
	state.owner_once = sample.owner_once
	state.owner_calls = 0
	state.no_space = sample.no_space
	state.owner_swap = sample.owner_swap
	directory := os.getenv('ALPM_METADATA_LOCALE')
	assert C.bindtextdomain(c'libalpm', unsafe { &char(directory.str) }) != unsafe { nil }
	fds := os.ls('/proc/self/fd') or { panic(err) }
	state.fds = fds.len
}

fn metadata_finish(mut trace MetadataTrace, base string, sample MetadataCase, success bool) !MetadataResult {
	trace.result.success = success
	trace.result.code = trace.state()
	assert os.ls('/proc/self/fd')!.len == metadata_fault.fds
	if sample.permissions {
		assert metadata_fault.mode_calls > 0, '${base}: ${sample.name}'
	}
	if sample.times {
		assert metadata_fault.time_calls > 0, '${base}: ${sample.name}'
	}
	if sample.owner_once {
		assert metadata_fault.owner_calls == 1, '${base}: ${sample.name}'
	}
	mut state := unsafe { metadata_fault }
	state.base = ''
	path := if sample.owner_swap {
		os.join_path(base, 'root/held')
	} else if sample.kind == 'database' {
		os.join_path(base, 'db/local/app-1-1/install')
	} else if sample.kind == 'pacnew' {
		os.join_path(base, 'root/payload.pacnew')
	} else {
		os.join_path(base, 'root/payload')
	}
	info := os.lstat(path) or { return error('${sample.name}: ${path}: ${err}; commit=${success}, result=${trace.result}') }
	trace.result.mode = info.mode & 0o7777
	trace.result.uid = u32(info.uid)
	trace.result.gid = u32(info.gid)
	trace.result.mtime = if sample.times { 0 } else { info.mtime }
	if sample.kind in ['file', 'pacnew', 'database'] {
		assert os.read_file(path)! == 'x'
	}
	if sample.times {
		assert info.mtime != 12345
	}
	if sample.kind == 'pacnew' {
		assert os.read_file(os.join_path(base, 'root/payload'))! == 'kept'
	}
	return trace.result
}

fn metadata_reference(base string, sample MetadataCase, reenter bool) !MetadataResult {
	handle := reference.initialize(os.join_path(base, 'root'), os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	handle.option_add_cachedir(os.join_path(base, 'cache'))!
	if sample.kind == 'pacnew' { handle.option_add_noupgrade('payload')! }
	handle.trans_init(.no_deps | .no_hooks | .no_scriptlet)!
	defer { handle.trans_release() or { eprintln(err) } }
	handle.add_pkg(handle.pkg_load(os.join_path(base, 'app.pkg.tar'), 1, 0)!)!
	handle.trans_prepare()!.free()
	mut trace := &MetadataTrace{ base: base, reenter: reenter, old: handle }
	adapter := C.v_alpm_reference_log_install(handle, metadata_reference_log, trace)
	defer { C.v_alpm_reference_log_remove(handle, adapter) }
	metadata_arm(base, sample)
	mut success := true
	handle.trans_commit() or { success = false }
	return metadata_finish(mut trace, base, sample, success)
}

fn metadata_public(base string, sample MetadataCase, reenter bool) !MetadataResult {
	handle := facade.initialize(os.join_path(base, 'root'), os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	handle.option_add_cachedir(os.join_path(base, 'cache'))!
	if sample.kind == 'pacnew' { handle.option_add_noupgrade('payload')! }
	handle.trans_init(.no_deps | .no_hooks | .no_scriptlet)!
	defer { handle.trans_release() or { eprintln(err) } }
	handle.add_pkg(handle.pkg_load(os.join_path(base, 'app.pkg.tar'), 1, 0)!)!
	handle.trans_prepare()!.free()
	mut trace := &MetadataTrace{ base: base, reenter: reenter, public: handle }
	handle.option_set_logcb_line(metadata_public_log, trace)!
	metadata_arm(base, sample)
	mut success := true
	handle.trans_commit() or { success = false }
	return metadata_finish(mut trace, base, sample, success)
}

fn metadata_core(base string, sample MetadataCase, reenter bool) !MetadataResult {
	mut handle := engine.initialize(os.join_path(base, 'root'), os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	handle.add_string_list(.cache_dirs, os.join_path(base, 'cache'))!
	if sample.kind == 'pacnew' { handle.add_string_list(.no_upgrade, 'payload')! }
	handle.start_transaction(.no_deps | .no_hooks | .no_scriptlet)!
	defer { handle.release_transaction() or { eprintln(err) } }
	handle.add_package(handle.load_package(os.join_path(base, 'app.pkg.tar'), true, 0)!)!
	assert handle.prepare_transaction()!.success
	mut trace := &MetadataTrace{ base: base, reenter: reenter, native: handle }
	handle.set_log_callback(metadata_core_log, trace)!
	metadata_arm(base, sample)
	mut success := true
	handle.commit_transaction() or { success = false }
	return metadata_finish(mut trace, base, sample, success)
}

fn run() ! {
	if os.args.len != 3 {
		return error('requires a private mount namespace')
	}
	if os.args[2] == 'ordinary-user' {
		if C.geteuid() == 0 { return error('ordinary-user mode requires an unprivileged process') }
	} else if os.readlink('/proc/self/ns/mnt')! == os.args[2] {
		return error('requires a private mount namespace')
	}
	assert os.setenv('LC_ALL', 'C', true) == 0
	base := os.args[1]
	locale_dir := os.join_path(base, 'locale')
	localefixtures.write(os.join_path(locale_dir, 'zz/LC_MESSAGES/libalpm.mo'), {
		'warning given when extracting %s (%s)\n': 'extraction warning: %1$s (%2$s)\n'
	})!
	assert os.setenv('LANGUAGE', 'zz', true) == 0
	assert os.setenv('ALPM_METADATA_LOCALE', locale_dir, true) == 0
	samples := [
		MetadataCase{ name: 'plain' },
		MetadataCase{ name: 'owner', uid: 1234 },
		MetadataCase{ name: 'suid', uid: 1234, mode: 0o4755 },
		MetadataCase{ name: 'sgid', gid: 1234, mode: 0o2755 },
		MetadataCase{ name: 'both-bits', uid: 1234, gid: 1234, mode: 0o6755 },
		MetadataCase{ name: 'suid-with-sgid', uid: 1234, mode: 0o6755 },
		MetadataCase{ name: 'owner-directory', uid: 1234, kind: 'directory' },
		MetadataCase{ name: 'owner-symlink', uid: 1234, kind: 'symlink' },
		MetadataCase{ name: 'owner-fifo', uid: 1234, kind: 'fifo' },
		MetadataCase{ name: 'owner-database', uid: 1234, kind: 'database' },
		MetadataCase{ name: 'owner-pacnew', uid: 1234, kind: 'pacnew' },
		MetadataCase{ name: 'xattr', attrs: ['trusted.alpm_metadata'] },
		MetadataCase{ name: 'xattrs', attrs: ['trusted.alpm_metadata', 'trusted.alpm_second'] },
		MetadataCase{ name: 'xattr-unsupported', attrs: ['xfsroot.obsolete'] },
		MetadataCase{ name: 'xattr-mixed', attrs: ['xfsroot.obsolete', 'trusted.alpm_metadata'] },
		MetadataCase{ name: 'owner-xattr', uid: 1234, attrs: ['trusted.alpm_metadata'] },
		MetadataCase{ name: 'permissions', mode: 0o4755, permissions: true },
		MetadataCase{ name: 'times', times: true },
		MetadataCase{ name: 'all-failures', uid: 1234, mode: 0o4755, attrs: ['trusted.alpm_metadata'], permissions: true, times: true },
		MetadataCase{ name: 'xattr-filesystem', attrs: ['unsupported.alpm_metadata'] },
		MetadataCase{ name: 'acl-skip', attrs: ['system.posix_acl_access'] },
		MetadataCase{ name: 'directory-permissions', kind: 'directory', permissions: true },
		MetadataCase{ name: 'directory-times', kind: 'directory', times: true },
		MetadataCase{ name: 'ownership-retry', owner_once: true },
	]
	mut count := 0
	for locale in ['C', 'en_US.UTF-8'] {
		assert C.setlocale(C.LC_ALL, unsafe { &char(locale.str) }) != unsafe { nil }
		for reenter in [false, true] {
			for sample in samples {
				path := os.join_path(base, '${locale}-${reenter}-${sample.name}')
				old := os.join_path(path, 'reference')
				metadata_fixture(old, sample)!
				expected := metadata_reference(old, sample, reenter)!
				assert expected.success, '${sample.name}: ${expected}'
				assert expected.logs.len == if sample.name in ['plain', 'xattr-unsupported', 'acl-skip',
					'directory-permissions', 'directory-times', 'ownership-retry'] {
					0
				} else {
					1
				}, '${sample.name}: ${expected}'
				if locale != 'C' && expected.logs.len > 0 {
					assert expected.logs[0].starts_with('2:extraction warning:')
				}
				for backend in ['core', 'public'] {
					fixture := os.join_path(path, backend)
					metadata_fixture(fixture, sample)!
					actual := if backend == 'core' {
						metadata_core(fixture, sample, reenter)!
					} else {
						metadata_public(fixture, sample, reenter)!
					}
					context := '${locale}/${reenter}/${sample.name}/${backend}\nnative: ${actual}\nreference: ${expected}'
					assert actual.success == expected.success && actual.code == expected.code, context
					assert actual.logs == expected.logs && actual.states == expected.states, context
					assert actual.uid == expected.uid && actual.gid == expected.gid && actual.mtime == expected.mtime, context
					if sample.permissions {
						// native keeps its private creation mode if the final permission restore fails.
						assert actual.mode == if sample.kind == 'directory' {
							u32(0o700)
						} else {
							u32(0o600)
						}, context
						assert expected.mode == 0o755, context
					} else {
						assert actual.mode == expected.mode, context
					}
				}
				count++
			}
		}
	}
	println('${count} extraction metadata comparisons verified')
	for sample in [
		MetadataCase{ name: 'space-permissions', mode: 0o4755, permissions: true, no_space: true },
		MetadataCase{ name: 'space-times', times: true, no_space: true },
		MetadataCase{ name: 'ownership-swap', owner_once: true, owner_swap: true },
	] {
		for backend in ['core', 'public'] {
			fixture := os.join_path(base, sample.name, backend)
			metadata_fixture(fixture, sample)!
			if sample.owner_swap {
				os.write_file(os.join_path(fixture, 'outside'), 'sentinel')!
				os.chmod(os.join_path(fixture, 'outside'), 0o4755)!
			}
			result := if backend == 'core' {
				metadata_core(fixture, sample, false)!
			} else {
				metadata_public(fixture, sample, false)!
			}
			if sample.no_space {
				assert !result.success && result.code == int(engine.Errno.trans_abort), '${sample.name}: ${result}'
				assert !os.exists(os.join_path(fixture, 'db/local/app-1-1/desc'))
				assert result.logs.len == 3 && result.logs.all(it.starts_with('1:')), '${sample.name}: ${result}'
			} else {
				assert result.success && result.logs.len == 0
				assert os.read_file(os.join_path(fixture, 'outside'))! == 'sentinel'
				assert os.stat(os.join_path(fixture, 'outside'))!.mode & 0o7777 == 0o4755
			}
		}
	}
	println('native metadata failure and inode guards verified')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
