module main

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import nspkg.tests.coracle as reference
import nspkg.tests.installfixtures
import nspkg.tests.localefixtures
import os

#include "@DIR/reference_log.h"
#include <locale.h>
#include <libintl.h>

type InstallLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, InstallLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)
fn C.setlocale(i32, &char) &char
fn C.bindtextdomain(const_domain &char, const_directory &char) &char

struct InstallLogResult {
mut:
	success      bool
	code         int
	logs         []string
	states       []int
	events       []string
	event_states []int
	recorded     bool
}

struct InstallLogTrace {
	root     string
	scenario string
	reenter  bool
	old      &reference.Handle = unsafe { nil }
	public   &facade.Handle    = unsafe { nil }
mut:
	native   &engine.Handle = unsafe { nil }
	result   InstallLogResult
	injected bool
}

fn (trace &InstallLogTrace) state() int {
	if trace.old != unsafe { nil } { return int(trace.old.errno()) }
	if trace.public != unsafe { nil } { return int(trace.public.errno()) }
	return int(trace.native.errno())
}

fn (mut trace InstallLogTrace) log(level u32, message string) {
	if level !in [u32(1), 2] { return }
	trace.result.logs << '${level}:' + message.replace(trace.root + '/', 'ROOT/')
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

fn install_reference_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &InstallLogTrace(context) }
	trace.log(level, unsafe { tos_clone(message) })
}

fn install_public_log(context voidptr, level facade.LogLevel, message &u8) {
	install_reference_log(context, u32(level), message)
}

fn install_core_log(context voidptr, level engine.LogLevel, message string) {
	mut trace := unsafe { &InstallLogTrace(context) }
	trace.log(u32(level), message)
}

fn (mut trace InstallLogTrace) event(kind string) {
	trace.result.events << kind
	trace.result.event_states << trace.state()
	if kind != 'package:start' || !trace.scenario.starts_with('directory-') { return }
	path := os.join_path(trace.root, 'usr/bin/app')
	if os.exists(path) { os.rm(path) or { panic(err) } }
	os.mkdir(path) or { panic(err) }
	trace.injected = true
}

fn install_log_reference_event(context voidptr, event &reference.Event) {
	mut trace := unsafe { &InstallLogTrace(context) }
	match unsafe { event.type_ } {
		.transaction_start { trace.event('transaction:start') }
		.transaction_done { trace.event('transaction:done') }
		.package_operation_start { trace.event('package:start') }
		.package_operation_done { trace.event('package:done') }
		else {}
	}
}

fn install_log_public_event(context voidptr, event &facade.Event) {
	install_log_reference_event(context, unsafe { &reference.Event(event) })
}

fn install_log_core_event(context voidptr, event engine.CommitEvent) {
	mut trace := unsafe { &InstallLogTrace(context) }
	match event.kind {
		.transaction_start { trace.event('transaction:start') }
		.transaction_done { trace.event('transaction:done') }
		.package_install_start { trace.event('package:start') }
		.package_install_done { trace.event('package:done') }
		else {}
	}
}

fn install_log_fixture(base string, scenario string) !installfixtures.Fixture {
	mut extra := []archivefixtures.Entry{}
	if scenario == 'missing-multiple' {
		extra = [archivefixtures.Entry{ name: 'omitted/', directory: true },
			archivefixtures.Entry{ name: 'omitted/second', text: 'must not appear' }]
	}
	return installfixtures.create(base, installfixtures.Scenario{
		name:          scenario
		installed:     scenario == 'directory-upgrade'
		missing_local: scenario != 'directory-upgrade'
		mtree:         scenario.starts_with('missing-')
		extra_entries: extra
	})
}

fn install_log_catalog() {
	directory := os.getenv('ALPM_INSTALL_LOG_LOCALE')
	assert C.bindtextdomain(c'libalpm', unsafe { &char(directory.str) }) != unsafe { nil }
}

fn install_log_reference(fixture installfixtures.Fixture, scenario string, reenter bool) !InstallLogResult {
	handle := reference.initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	install_log_catalog()
	handle.option_add_cachedir(fixture.cache)!
	if scenario.ends_with('noextract') { handle.option_add_no_extract('*')! }
	mut flags := reference.TransFlag.no_deps | .no_hooks | .no_scriptlet
	if scenario.ends_with('db-only') { flags.set(.db_only) }
	handle.trans_init(flags)!
	defer { handle.trans_release() or { eprintln(err) } }
	handle.add_pkg(handle.pkg_load(fixture.archives[0], 1, 0)!)!
	handle.trans_prepare()!.free()
	mut trace := &InstallLogTrace{ root: fixture.root, scenario: scenario, reenter: reenter, old: handle }
	handle.option_set_eventcb(install_log_reference_event, trace)!
	adapter := C.v_alpm_reference_log_install(handle, install_reference_log, trace)
	defer { C.v_alpm_reference_log_remove(handle, adapter) }
	mut succeeded := true
	handle.trans_commit() or { succeeded = false }
	trace.result.success = succeeded
	trace.result.code = int(handle.errno())
	trace.result.recorded = os.exists(os.join_path(fixture.db, 'local/app-2-1/desc'))
	assert trace.injected == scenario.starts_with('directory-')
	return trace.result
}

fn install_log_public(fixture installfixtures.Fixture, scenario string, reenter bool) !InstallLogResult {
	handle := facade.initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	install_log_catalog()
	handle.option_add_cachedir(fixture.cache)!
	if scenario.ends_with('noextract') { handle.option_add_no_extract('*')! }
	mut flags := facade.TransFlag.no_deps | .no_hooks | .no_scriptlet
	if scenario.ends_with('db-only') { flags.set(.db_only) }
	handle.trans_init(flags)!
	defer { handle.trans_release() or { eprintln(err) } }
	handle.add_pkg(handle.pkg_load(fixture.archives[0], 1, 0)!)!
	handle.trans_prepare()!.free()
	mut trace := &InstallLogTrace{ root: fixture.root, scenario: scenario, reenter: reenter, public: handle }
	handle.option_set_eventcb(install_log_public_event, trace)!
	handle.option_set_logcb_line(install_public_log, trace)!
	mut succeeded := true
	handle.trans_commit() or { succeeded = false }
	trace.result.success = succeeded
	trace.result.code = int(handle.errno())
	trace.result.recorded = os.exists(os.join_path(fixture.db, 'local/app-2-1/desc'))
	assert trace.injected == scenario.starts_with('directory-')
	return trace.result
}

fn install_log_core(fixture installfixtures.Fixture, scenario string, reenter bool) !InstallLogResult {
	mut handle := engine.initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	install_log_catalog()
	handle.add_string_list(.cache_dirs, fixture.cache)!
	if scenario.ends_with('noextract') { handle.add_string_list(.no_extract, '*')! }
	mut flags := engine.TransactionFlag.no_deps | .no_hooks | .no_scriptlet
	if scenario.ends_with('db-only') { flags.set(.db_only) }
	handle.start_transaction(flags)!
	defer { handle.release_transaction() or { eprintln(err) } }
	handle.add_package(handle.load_package(fixture.archives[0], true, 0)!)!
	assert handle.prepare_transaction()!.success
	mut trace := &InstallLogTrace{ root: fixture.root, scenario: scenario, reenter: reenter, native: handle }
	handle.set_commit_callback(install_log_core_event, trace)!
	handle.set_log_callback(install_core_log, trace)!
	mut succeeded := true
	handle.commit_transaction() or { succeeded = false }
	trace.result.success = succeeded
	trace.result.code = int(handle.errno())
	trace.result.recorded = os.exists(os.join_path(fixture.db, 'local/app-2-1/desc'))
	assert trace.injected == scenario.starts_with('directory-')
	return trace.result
}

fn run() ! {
	if os.args.len != 3 || os.readlink('/proc/self/ns/mnt')! == os.args[2] {
		return error('requires a private mount namespace')
	}
	assert os.setenv('LC_ALL', 'C', true) == 0
	assert os.setenv('SOURCE_DATE_EPOCH', '1700000000', true) == 0
	base := os.args[1]
	locale_dir := os.join_path(base, 'locale')
	localefixtures.write(os.join_path(locale_dir, 'zz/LC_MESSAGES/libalpm.mo'), {
		'file not found in file list for package %s. skipping extraction of %s\n': 'missing entry: %2$s in %1$s\n'
		'extract: not overwriting dir with file %s\n':                             'preserving directory: %s\n'
		'problem occurred while installing %s\n':                                  'installation failed: %s\n'
		'problem occurred while upgrading %s\n':                                   'upgrade failed: %s\n'
	})!
	assert os.setenv('ALPM_INSTALL_LOG_LOCALE', locale_dir, true) == 0
	assert os.setenv('LANGUAGE', 'zz', true) == 0
	mut cases := 0
	for locale in ['C', 'en_US.UTF-8'] {
		assert C.setlocale(C.LC_ALL, unsafe { &char(locale.str) }) != unsafe { nil }
		for reenter in [false, true] {
			for scenario in ['missing-list', 'missing-noextract', 'missing-db-only', 'missing-multiple',
				'directory-fresh', 'directory-upgrade', 'directory-noextract'] {
				path := os.join_path(base, '${locale}-${reenter}-${scenario}')
				old := install_log_fixture(os.join_path(path, 'reference'), scenario)!
				expected := install_log_reference(old, scenario, reenter)!
				failed := scenario in ['directory-fresh', 'directory-upgrade']
				assert expected.success == !failed, '${scenario}: ${expected}'
				count := if failed || scenario == 'missing-multiple' {
					3
				} else if scenario in ['missing-list', 'missing-noextract'] {
					1
				} else {
					0
				}
				assert expected.logs.len == count, '${scenario}: ${expected}'
				if locale != 'C' && count > 0 {
					prefix := if failed { '1:preserving directory:' } else { '2:missing entry:' }
					assert expected.logs[0].starts_with(prefix), '${scenario}: ${expected}'
				}
				for backend in ['core', 'public'] {
					fixture := install_log_fixture(os.join_path(path, backend), scenario)!
					actual := if backend == 'core' {
						install_log_core(fixture, scenario, reenter)!
					} else {
						install_log_public(fixture, scenario, reenter)!
					}
					context := '${locale}/${reenter}/${scenario}/${backend}\nnative: ${actual}\nreference: ${expected}'
					assert actual.logs == expected.logs, context
					assert actual.states == expected.states, context
					assert actual.success == expected.success && actual.code == expected.code, context
					if failed {
						// native failures must not record an incomplete install or emit package completion.
						assert expected.recorded && !actual.recorded, context
						assert 'package:done' in expected.events && 'package:done' !in actual.events, context
						assert os.is_dir(os.join_path(fixture.root, 'usr/bin/app'))
					} else {
						assert actual == expected, context
						assert installfixtures.snapshot(fixture.root)! == installfixtures.snapshot(old.root)!, context
						assert installfixtures.snapshot(fixture.db)! == installfixtures.snapshot(old.db)!, context
					}
				}
				cases++
			}
		}
	}
	println('${cases} install diagnostic comparisons verified')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
