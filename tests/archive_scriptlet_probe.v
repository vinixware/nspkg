module main

import nspkg as facade
import nspkg.engine
import nspkg.tests.coracle as reference
import nspkg.tests.installfixtures
import nspkg.tests.localefixtures
import nspkg.tests.processfixtures
import nspkg.tests.signaturefixtures
import os

#include "@DIR/reference_log.h"
#include <locale.h>
#include <libintl.h>

type ScriptletLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, ScriptletLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)
fn C.setlocale(i32, &char) &char
fn C.bindtextdomain(const_domain &char, const_directory &char) &char

struct ScriptletResult {
mut:
	success bool
	code    int
	items   []string
	states  []int
}

struct ScriptletLogTrace {
	root    string
	reenter bool
	old     &reference.Handle = unsafe { nil }
	public  &facade.Handle    = unsafe { nil }
mut:
	native &engine.Handle = unsafe { nil }
	result ScriptletResult
}

fn (trace &ScriptletLogTrace) state() int {
	if trace.old != unsafe { nil } { return int(trace.old.errno()) }
	if trace.public != unsafe { nil } { return int(trace.public.errno()) }
	return int(trace.native.errno())
}

fn (trace &ScriptletLogTrace) normalized(line string) string {
	mut text := line.replace(trace.root + '/', 'ROOT/')
	if at := text.index('/tmp/alpm_') {
		start := at + '/tmp/alpm_'.len
		mut end := start
		for end < text.len && text[end] !in [`/`, `\n`, ` `] { end++ }
		text = text[..start] + 'STAGE' + text[end..]
	}
	return text.replace('/usr/bin/bash:', 'SHELL:').replace('alpm-scriptlet:', 'SHELL:')
}

fn (mut trace ScriptletLogTrace) output(line string) {
	trace.result.items << 'output:' + trace.normalized(line)
	if !line.starts_with('staged:') && !line.starts_with('staged-post:') { return }
	tmp := os.join_path(trace.root, 'tmp')
	entries := (os.ls(tmp) or { panic(err) }).filter(it.starts_with('alpm_'))
	assert entries.len == 1
	info := os.stat(os.join_path(tmp, entries[0], '.INSTALL')) or { panic(err) }
	trace.result.items << 'mode:${line.all_before(':')}:${info.mode & 0o7777:o}'
}

fn (mut trace ScriptletLogTrace) log(level u32, line string) {
	if level !in [u32(1), 2] { return }
	text := trace.normalized(line)
	trace.result.items << 'log:${level}:${text}'
	trace.result.states << trace.state()
	if trace.reenter {
		if trace.old != unsafe { nil } {
			trace.old.register_syncdb('', 0) or { return }
		} else if trace.public != unsafe { nil } {
			trace.public.register_syncdb('', 0) or { return }
		} else {
			trace.native.register_syncdb('', 0) or { return }
		}
	}
}

fn scriptlet_reference_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &ScriptletLogTrace(context) }
	trace.log(level, unsafe { tos_clone(message) })
}

fn scriptlet_public_log(context voidptr, level facade.LogLevel, message &u8) {
	scriptlet_reference_log(context, u32(level), message)
}

fn scriptlet_native_log(context voidptr, level engine.LogLevel, message string) {
	mut trace := unsafe { &ScriptletLogTrace(context) }
	trace.log(u32(level), message)
}

fn scriptlet_reference_event(context voidptr, event &reference.Event) {
	mut trace := unsafe { &ScriptletLogTrace(context) }
	kind := unsafe { event.type_ }
	match kind {
		.transaction_start, .transaction_done { trace.result.items << kind.str() }
		.package_operation_start, .package_operation_done {
			trace.result.items << '${kind}:${unsafe { event.package_operation.operation }}'
		}
		.scriptlet_info {
			trace.output(unsafe { tos_clone(event.scriptlet_info.line) })
		}
		else {}
	}
}

fn scriptlet_public_event(context voidptr, event &facade.Event) {
	scriptlet_reference_event(context, unsafe { &reference.Event(event) })
}

fn scriptlet_native_event(context voidptr, event engine.CommitEvent) {
	mut trace := unsafe { &ScriptletLogTrace(context) }
	match event.kind {
		.transaction_start, .transaction_done { trace.result.items << event.kind.str() }
		.package_install_start {
			trace.result.items << 'package_operation_start:${event.operation}'
		}
		.package_install_done { trace.result.items << 'package_operation_done:${event.operation}' }
		.scriptlet_info { trace.output(event.line) }
		else {}
	}
}

fn scriptlet_fixture(runtime processfixtures.Runtime, base string, scenario string) !installfixtures.Fixture {
	upgrade := scenario.starts_with('upgrade-')
	phase := if upgrade { 'pre_upgrade' } else { 'pre_install' }
	mut script := '${phase}() { printf "staged:%s\\n" "$1"; }\n'
	if scenario in ['normal', 'upgrade-normal'] {
		post := if upgrade { 'post_upgrade' } else { 'post_install' }
		script += '${post}() { printf "staged-post:%s\\n" "$1"; }\n'
	}
	if scenario.contains('no-phase') { script = '# no phase in this scriptlet\n' }
	if scenario.contains('partial') { script += '# padding\n'.repeat(1024) }
	result := installfixtures.create(base, installfixtures.Scenario{
		name:          scenario
		installed:     upgrade
		missing_local: !upgrade
		scriptlet:     script
	})!
	runtime.install(result.root)!
	tmp := os.join_path(result.root, 'tmp')
	if scenario.contains('tmp-blocked') {
		os.write_file(tmp, 'blocked')!
	} else if scenario.contains('disk-full') || scenario.contains('partial') {
		os.mkdir_all(tmp)!
		signaturefixtures.command('mount', ['-t', 'tmpfs', '-o', 'size=4k,nr_inodes=64', 'tmpfs',
			tmp])!
		if scenario.contains('disk-full') {
			os.write_file(os.join_path(tmp, 'fill'), 'x'.repeat(4096))!
		}
	}
	return result
}

fn scriptlet_reference(fixture installfixtures.Fixture, scenario string, reenter bool) !ScriptletResult {
	handle := reference.initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	scriptlet_catalog()
	handle.option_add_cachedir(fixture.cache)!
	mut flags := reference.TransFlag.no_deps | .no_hooks
	if scenario == 'no-scriptlet' { flags.set(.no_scriptlet) }
	if scenario == 'db-only' { flags.set(.db_only) }
	handle.trans_init(flags)!
	defer { handle.trans_release() or { eprintln(err) } }
	handle.add_pkg(handle.pkg_load(fixture.archives[0], 1, 0)!)!
	handle.trans_prepare()!.free()
	mut trace := &ScriptletLogTrace{ root: fixture.root, reenter: reenter, old: handle }
	handle.option_set_eventcb(scriptlet_reference_event, trace)!
	adapter := C.v_alpm_reference_log_install(handle, scriptlet_reference_log, trace)
	defer { C.v_alpm_reference_log_remove(handle, adapter) }
	fds := os.ls('/proc/self/fd')!.len
	handle.trans_commit() or {
		trace.result.code = int(handle.errno())
		return trace.result
	}
	trace.result.success = true
	trace.result.code = int(handle.errno())
	assert os.ls('/proc/self/fd')!.len == fds
	return trace.result
}

fn scriptlet_public(fixture installfixtures.Fixture, scenario string, reenter bool) !ScriptletResult {
	handle := facade.initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	scriptlet_catalog()
	handle.option_add_cachedir(fixture.cache)!
	mut flags := facade.TransFlag.no_deps | .no_hooks
	if scenario == 'no-scriptlet' { flags.set(.no_scriptlet) }
	if scenario == 'db-only' { flags.set(.db_only) }
	handle.trans_init(flags)!
	defer { handle.trans_release() or { eprintln(err) } }
	handle.add_pkg(handle.pkg_load(fixture.archives[0], 1, 0)!)!
	handle.trans_prepare()!.free()
	mut trace := &ScriptletLogTrace{ root: fixture.root, reenter: reenter, public: handle }
	handle.option_set_eventcb(scriptlet_public_event, trace)!
	handle.option_set_logcb_line(scriptlet_public_log, trace)!
	fds := os.ls('/proc/self/fd')!.len
	handle.trans_commit() or {
		trace.result.code = int(handle.errno())
		return trace.result
	}
	trace.result.success = true
	trace.result.code = int(handle.errno())
	assert os.ls('/proc/self/fd')!.len == fds
	return trace.result
}

fn scriptlet_native(fixture installfixtures.Fixture, scenario string, reenter bool) !ScriptletResult {
	mut handle := engine.initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	scriptlet_catalog()
	handle.add_string_list(.cache_dirs, fixture.cache)!
	mut flags := engine.TransactionFlag.no_deps | .no_hooks
	if scenario == 'no-scriptlet' { flags.set(.no_scriptlet) }
	if scenario == 'db-only' { flags.set(.db_only) }
	handle.start_transaction(flags)!
	defer { handle.release_transaction() or { eprintln(err) } }
	handle.add_package(handle.load_package(fixture.archives[0], true, 0)!)!
	assert handle.prepare_transaction()!.success
	mut trace := &ScriptletLogTrace{ root: fixture.root, reenter: reenter, native: handle }
	handle.set_commit_callback(scriptlet_native_event, trace)!
	handle.set_log_callback(scriptlet_native_log, trace)!
	fds := os.ls('/proc/self/fd')!.len
	handle.commit_transaction() or {
		trace.result.code = int(handle.errno())
		return trace.result
	}
	trace.result.success = true
	trace.result.code = int(handle.errno())
	assert os.ls('/proc/self/fd')!.len == fds
	return trace.result
}

fn scriptlet_catalog() {
	directory := os.getenv('ALPM_SCRIPTLET_LOCALE')
	assert C.bindtextdomain(c'libalpm', unsafe { &char(directory.str) }) != unsafe { nil }
}

fn run() ! {
	if os.args.len != 3 || os.readlink('/proc/self/ns/mnt')! == os.args[2] {
		return error('requires a private mount namespace')
	}
	signaturefixtures.command('mount', ['--make-rprivate', '/'])!
	base := os.args[1]
	assert os.setenv('LC_ALL', 'C', true) == 0
	assert os.setenv('SOURCE_DATE_EPOCH', '1700000000', true) == 0
	runtime := processfixtures.create(os.join_path(base, 'runtime'))!
	locale_dir := os.join_path(base, 'locale')
	localefixtures.write(os.join_path(locale_dir, 'zz/LC_MESSAGES/libalpm.mo'), {
		'warning given when extracting %s (%s)\n': 'extract warning: %1$s (%2$s)\n'
		'could not extract %s (%s)\n':             'extract error: %1$s (%2$s)\n'
		'could not create temp directory\n':       'temp directory failed\n'
	})!
	assert C.bindtextdomain(c'libalpm', unsafe { &char(locale_dir.str) }) != unsafe { nil }
	assert os.setenv('LANGUAGE', 'zz', true) == 0
	assert os.setenv('ALPM_SCRIPTLET_LOCALE', locale_dir, true) == 0
	mut cases := 0
	for locale in ['C', 'en_US.UTF-8'] {
		assert C.setlocale(C.LC_ALL, unsafe { &char(locale.str) }) != unsafe { nil }
		for reenter in [false, true] {
			for scenario in ['normal', 'no-phase', 'tmp-blocked', 'no-phase-tmp-blocked', 'disk-full',
				'no-phase-disk-full', 'partial', 'upgrade-normal', 'upgrade-disk-full',
				'upgrade-partial', 'no-scriptlet', 'db-only'] {
				path := os.join_path(base, '${locale}-${reenter}-${scenario}')
				old := scriptlet_fixture(runtime, os.join_path(path, 'reference'), scenario)!
				expected := scriptlet_reference(old, scenario, reenter)!
				assert expected.success, '${scenario}: ${expected}'
				if scenario in ['normal', 'upgrade-normal'] {
					assert expected.items.filter(it.starts_with('mode:')).len == 2
				}
				if scenario.contains('disk-full') || scenario.contains('partial') {
					assert expected.items.any(it.starts_with('log:2:')), '${scenario}: ${expected}'
					if locale != 'C' {
						assert expected.items.any(it.contains('extract warning:')), '${scenario}: ${expected}'
					}
				}
				for backend in ['core', 'public'] {
					fixture := scriptlet_fixture(runtime, os.join_path(path, backend), scenario)!
					actual := if backend == 'core' {
						scriptlet_native(fixture, scenario, reenter)!
					} else {
						scriptlet_public(fixture, scenario, reenter)!
					}
					assert actual == expected, '${locale}/${reenter}/${scenario}/${backend}\nnative: ${actual}\nreference: ${expected}'
					assert installfixtures.snapshot(fixture.root)! == installfixtures.snapshot(old.root)!, '${scenario}/${backend}: root'
					assert installfixtures.snapshot(fixture.db)! == installfixtures.snapshot(old.db)!, '${scenario}/${backend}: database'
				}
				cases++
			}
		}
	}
	println('${cases} archive scriptlet comparisons verified')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
