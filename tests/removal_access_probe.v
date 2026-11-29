module main

import nspkg as facade
import nspkg.engine
import nspkg.tests.coracle as reference
import nspkg.tests.localefixtures
import nspkg.tests.signaturefixtures
import os

#include "@DIR/reference_log.h"
#include <locale.h>
#include <libintl.h>

type AccessLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, AccessLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)
fn C.setlocale(i32, &char) &char
fn C.bindtextdomain(const_domain &char, const_directory &char) &char

struct AccessResult {
mut:
	success  bool
	code     int
	logs     []string
	states   []int
	events   []string
	recorded bool
}

struct AccessLogTrace {
	root    string
	reenter bool
	old     &reference.Handle = unsafe { nil }
	public  &facade.Handle    = unsafe { nil }
mut:
	native &engine.Handle = unsafe { nil }
	result AccessResult
}

fn (trace &AccessLogTrace) state() int {
	if trace.old != unsafe { nil } { return int(trace.old.errno()) }
	if trace.public != unsafe { nil } { return int(trace.public.errno()) }
	return int(trace.native.errno())
}

fn (mut trace AccessLogTrace) log(level u32, line string) {
	if level !in [u32(1), 2] { return }
	trace.result.logs << '${level}:' + line.replace(trace.root, 'ROOT')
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

fn access_old_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &AccessLogTrace(context) }
	trace.log(level, unsafe { tos_clone(message) })
}

fn access_public_log(context voidptr, level facade.LogLevel, message &u8) {
	access_old_log(context, u32(level), message)
}

fn access_core_log(context voidptr, level engine.LogLevel, message string) {
	mut trace := unsafe { &AccessLogTrace(context) }
	trace.log(u32(level), message)
}

fn access_old_event(context voidptr, event &reference.Event) {
	mut trace := unsafe { &AccessLogTrace(context) }
	match unsafe { event.type_ } {
		.transaction_start { trace.result.events << 'transaction:start' }
		.transaction_done { trace.result.events << 'transaction:done' }
		.package_operation_start { trace.result.events << 'package:start' }
		.package_operation_done { trace.result.events << 'package:done' }
		else {}
	}
}

fn access_public_event(context voidptr, event &facade.Event) {
	access_old_event(context, unsafe { &reference.Event(event) })
}

fn access_core_event(context voidptr, event engine.CommitEvent) {
	mut trace := unsafe { &AccessLogTrace(context) }
	match event.kind {
		.transaction_start { trace.result.events << 'transaction:start' }
		.transaction_done { trace.result.events << 'transaction:done' }
		.package_remove_start { trace.result.events << 'package:start' }
		.package_remove_done { trace.result.events << 'package:done' }
		else {}
	}
}

fn access_fixture(base string, scenario string) ! {
	root := os.join_path(base, 'root')
	entry := os.join_path(base, 'db/local/app-1-1')
	os.mkdir_all(root)!
	os.mkdir_all(entry)!
	os.write_file(os.join_path(base, 'db/local/ALPM_DB_VERSION'), '9\n')!
	os.write_file(os.join_path(entry, 'desc'), '%NAME%\napp\n\n%VERSION%\n1-1\n\n')!
	if scenario == 'mount-directory' {
		directory := os.join_path(root, 'mount')
		os.mkdir(directory)!
		signaturefixtures.command('mount', ['-t', 'tmpfs', 'tmpfs', directory])!
		os.write_file(os.join_path(directory, 'retained'), 'retained')!
		signaturefixtures.command('mount', ['-o', 'remount,bind,ro', directory])!
		os.write_file(os.join_path(entry, 'files'), '%FILES%\nmount/\n\n')!
		return
	}
	os.write_file(os.join_path(entry, 'files'), '%FILES%\npayload\n\n')!
	if scenario in ['dangling-link', 'cyclic-link'] {
		os.symlink(if scenario == 'cyclic-link' { 'payload' } else { 'absent' }, os.join_path(root, 'payload'))!
		return
	}
	path := os.join_path(root, if scenario == 'readonly-link' { 'target' } else { 'payload' })
	os.write_file(path, 'retained')!
	if scenario == 'readonly-link' { os.symlink('target', os.join_path(root, 'payload'))! }
	if scenario != 'writable' {
		signaturefixtures.command('mount', ['--bind', path, path])!
		signaturefixtures.command('mount', ['-o', 'remount,bind,ro', path])!
	}
}

fn access_catalog() {
	directory := os.getenv('ALPM_REMOVAL_ACCESS_LOCALE')
	assert C.bindtextdomain(c'libalpm', unsafe { &char(directory.str) }) != unsafe { nil }
}

fn access_reference(base string, scenario string, reenter bool) !AccessResult {
	handle := reference.initialize(os.join_path(base, 'root'), os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	access_catalog()
	if scenario == 'skip-upgrade' { handle.option_add_noupgrade('payload')! }
	mut flags := reference.TransFlag.no_deps | .no_hooks | .no_scriptlet
	if scenario == 'db-only' { flags.set(.db_only) }
	handle.trans_init(flags)!
	defer { handle.trans_release() or { eprintln(err) } }
	db := handle.get_localdb()!
	handle.remove_pkg(db.get_pkg('app') or { return error('missing fixture') })!
	handle.trans_prepare()!.free()
	mut trace := &AccessLogTrace{ root: os.join_path(base, 'root'), reenter: reenter, old: handle }
	handle.option_set_eventcb(access_old_event, trace)!
	adapter := C.v_alpm_reference_log_install(handle, access_old_log, trace)
	defer { C.v_alpm_reference_log_remove(handle, adapter) }
	mut success := true
	fds := os.ls('/proc/self/fd')!.len
	handle.trans_commit() or { success = false }
	trace.result.success = success
	trace.result.code = int(handle.errno())
	trace.result.recorded = os.exists(os.join_path(base, 'db/local/app-1-1/desc'))
	assert os.ls('/proc/self/fd')!.len == fds
	return trace.result
}

fn access_public(base string, scenario string, reenter bool) !AccessResult {
	handle := facade.initialize(os.join_path(base, 'root'), os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	access_catalog()
	if scenario == 'skip-upgrade' { handle.option_add_noupgrade('payload')! }
	mut flags := facade.TransFlag.no_deps | .no_hooks | .no_scriptlet
	if scenario == 'db-only' { flags.set(.db_only) }
	handle.trans_init(flags)!
	defer { handle.trans_release() or { eprintln(err) } }
	db := handle.get_localdb()!
	handle.remove_pkg(db.get_pkg('app') or { return error('missing fixture') })!
	handle.trans_prepare()!.free()
	mut trace := &AccessLogTrace{ root: os.join_path(base, 'root'), reenter: reenter, public: handle }
	handle.option_set_eventcb(access_public_event, trace)!
	handle.option_set_logcb_line(access_public_log, trace)!
	mut success := true
	fds := os.ls('/proc/self/fd')!.len
	handle.trans_commit() or { success = false }
	trace.result.success = success
	trace.result.code = int(handle.errno())
	trace.result.recorded = os.exists(os.join_path(base, 'db/local/app-1-1/desc'))
	assert os.ls('/proc/self/fd')!.len == fds
	return trace.result
}

fn access_core(base string, scenario string, reenter bool) !AccessResult {
	mut handle := engine.initialize(os.join_path(base, 'root'), os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	access_catalog()
	if scenario == 'skip-upgrade' { handle.add_string_list(.no_upgrade, 'payload')! }
	mut flags := engine.TransactionFlag.no_deps | .no_hooks | .no_scriptlet
	if scenario == 'db-only' { flags.set(.db_only) }
	handle.start_transaction(flags)!
	defer { handle.release_transaction() or { eprintln(err) } }
	mut db := handle.local_database()!
	handle.remove_package(db.get_pkg('app') or { return error('missing fixture') })!
	assert handle.prepare_transaction()!.success
	mut trace := &AccessLogTrace{ root: os.join_path(base, 'root'), reenter: reenter, native: handle }
	handle.set_commit_callback(access_core_event, trace)!
	handle.set_log_callback(access_core_log, trace)!
	mut success := true
	fds := os.ls('/proc/self/fd')!.len
	handle.commit_transaction() or { success = false }
	trace.result.success = success
	trace.result.code = int(handle.errno())
	trace.result.recorded = os.exists(os.join_path(base, 'db/local/app-1-1/desc'))
	assert os.ls('/proc/self/fd')!.len == fds
	return trace.result
}

fn run() ! {
	if os.args.len != 3 || os.readlink('/proc/self/ns/mnt')! == os.args[2] {
		return error('requires a private mount namespace')
	}
	signaturefixtures.command('mount', ['--make-rprivate', '/'])!
	assert os.setenv('LC_ALL', 'C', true) == 0
	base := os.args[1]
	locale_dir := os.join_path(base, 'locale')
	localefixtures.write(os.join_path(locale_dir, 'zz/LC_MESSAGES/libalpm.mo'), {
		"cannot remove file '%s': %s\n": 'removal blocked: %1$s (%2$s)\n'
	})!
	assert os.setenv('ALPM_REMOVAL_ACCESS_LOCALE', locale_dir, true) == 0
	assert os.setenv('LANGUAGE', 'zz', true) == 0
	mut cases := 0
	for locale in ['C', 'en_US.UTF-8'] {
		assert C.setlocale(C.LC_ALL, unsafe { &char(locale.str) }) != unsafe { nil }
		for reenter in [false, true] {
			for scenario in ['readonly', 'readonly-link', 'dangling-link', 'cyclic-link', 'writable',
				'skip-upgrade', 'db-only', 'mount-directory'] {
				path := os.join_path(base, '${locale}-${reenter}-${scenario}')
				old := os.join_path(path, 'reference')
				access_fixture(old, scenario)!
				expected := access_reference(old, scenario, reenter)!
				blocked := scenario == 'readonly'
				assert expected.success && expected.code == 0 && !expected.recorded, '${scenario}: ${expected}'
				assert expected.logs.len == if blocked { 1 } else { 0 }, '${scenario}: ${expected}'
				if blocked && locale != 'C' {
					assert expected.logs[0].starts_with('1:removal blocked:')
				}
				for backend in ['core', 'public'] {
					fixture := os.join_path(path, backend)
					access_fixture(fixture, scenario)!
					actual := if backend == 'core' {
						access_core(fixture, scenario, reenter)!
					} else {
						access_public(fixture, scenario, reenter)!
					}
					context := '${locale}/${reenter}/${scenario}/${backend}\nnative: ${actual}\nreference: ${expected}'
					assert actual.logs == expected.logs && actual.states == expected.states, context
					if blocked {
						// C ignores the preflight failure; native keeps the package record and primary error.
						assert !actual.success && actual.code == int(engine.Errno.pkg_cant_remove) && actual.recorded, context
						assert actual.events == ['transaction:start', 'package:start'], context
						assert os.read_file(os.join_path(fixture, 'root/payload'))! == 'retained'
					} else {
						assert actual == expected, context
						if scenario.ends_with('-link') {
							assert !os.is_link(os.join_path(fixture, 'root/payload'))
							if scenario == 'readonly-link' {
								assert os.read_file(os.join_path(fixture, 'root/target'))! == 'retained'
							}
						}
					}
				}
				cases++
			}
		}
	}
	println('${cases} removal access comparisons verified')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
