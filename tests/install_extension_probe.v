module main

import nspkg.tests.coracle as alpm
import nspkg.engine
import nspkg.tests.installfixtures
import nspkg.tests.archivefixtures
import nspkg.tests.processfixtures
import os

struct Trace {
	root    string
	logfile string
mut:
	action_count int
	items        []string
	interrupt    bool
	reference    &alpm.Handle   = unsafe { nil }
	native       &engine.Handle = unsafe { nil }
}

fn source_event(context voidptr, event &alpm.Event) {
	mut trace := unsafe { &Trace(context) }
	trace.capture_actions()
	kind := unsafe { event.type_ }
	match kind {
		.transaction_start, .transaction_done { trace.items << kind.str() }
		.package_operation_start, .package_operation_done {
			trace.items << '${kind}:${unsafe { event.package_operation.operation }}'
		}
		.hook_start, .hook_done { trace.items << '${kind}:${int(unsafe { event.hook.when })}' }
		.hook_run_start, .hook_run_done {
			trace.items << '${kind}:${unsafe { cstring_to_vstring(event.hook_run.name) }}'
		}
		.scriptlet_info {
			line := unsafe { cstring_to_vstring(event.scriptlet_info.line) }
			trace.items << 'output:' + line
			if trace.interrupt && line.starts_with('pre:') {
				trace.reference.trans_interrupt() or { assert false, err.msg() }
			}
		}
		else {}
	}
}

fn native_event(context voidptr, event engine.CommitEvent) {
	mut trace := unsafe { &Trace(context) }
	trace.capture_actions()
	match event.kind {
		.transaction_start, .transaction_done { trace.items << event.kind.str() }
		.package_install_start { trace.items << 'package_operation_start:${event.operation}' }
		.package_install_done { trace.items << 'package_operation_done:${event.operation}' }
		.package_remove_start { trace.items << 'package_operation_start:remove' }
		.package_remove_done { trace.items << 'package_operation_done:remove' }
		.hook_start, .hook_done { trace.items << '${event.kind}:${int(event.when)}' }
		.hook_run_start, .hook_run_done { trace.items << '${event.kind}:${event.name}' }
		.scriptlet_info {
			trace.items << 'output:' + event.line
			if trace.interrupt && event.line.starts_with('pre:') {
				assert trace.native.interrupt_transaction_async() == 0
			}
		}
		else {}
	}
}

fn hook(when string, kind string, target string, command string, extra string) string {
	return '[Trigger]\nOperation=Install\nOperation=Upgrade\nOperation=Remove\nType=${kind}\nTarget=${target}\n[Action]\nWhen=${when}\nExec=${command}\n${extra}\n'
}

fn fixture(runtime processfixtures.Runtime, base string, scenario string) !installfixtures.Fixture {
	mut scriptlet := r'pre_install() { printf "pre:%s:%s\n" "$1" "${2-}"; }
post_install() { printf "post:%s:%s\n" "$1" "${2-}"; }
pre_upgrade() { printf "pre:%s:%s\n" "$1" "$2"; test -f /old-only && printf "old:present\n"; }
post_upgrade() { printf "post:%s:%s\n" "$1" "$2"; if test -f /old-only; then printf "old:present\n"; else printf "old:absent\n"; fi; }
'
	if scenario == 'scriptlet-failure' {
		scriptlet += '\npre_upgrade() { printf "pre:failure\\n"; return 7; }\n'
	}
	installed_hook := hook('PostTransaction', 'Package', 'app', '/bin/sh -c "printf \'installed-hook\\n\'"', '')
	extra := if scenario in ['installed-hook', 'noextract-hook'] {
		[archivefixtures.Entry{ name: 'usr/share/libalpm/hooks/30-installed.hook', text: installed_hook }]
	} else {
		[]archivefixtures.Entry{}
	}
	config := installfixtures.Scenario{
		name:          scenario
		installed:     scenario != 'fresh'
		missing_local: scenario == 'fresh'
		version:       if scenario == 'reinstall' {
			'1-1'
		} else if scenario == 'downgrade' {
			'0.5-1'
		} else {
			'2-1'
		}
		second:        scenario == 'interrupt-first'
		scriptlet:     scriptlet
		extra_entries: extra
		remove_victim: scenario == 'remove-victim'
	}
	result := installfixtures.create(base, config)!
	runtime.install(result.root)!
	os.mkdir_all(os.join_path(result.root, 'sbin'))!
	os.write_file(os.join_path(result.root, 'etc', 'ld.so.conf'), '')!
	for path in ['sbin/ldconfig', 'usr/bin/ldconfig'] {
		full := os.join_path(result.root, path)
		os.write_file(full, '#!/bin/sh\nprintf "ldconfig\\n"\n')!
		os.chmod(full, 0o755)!
	}
	if scenario != 'fresh' {
		os.write_file(os.join_path(result.db, 'local', 'app-1-1', 'install'), 'pre_remove() { printf "unexpected-old-remove\\n"; }\npost_remove() { printf "unexpected-old-remove\\n"; }\n')!
	}
	if scenario == 'remove-victim' {
		os.write_file(os.join_path(result.db, 'local', 'victim-1-1', 'install'), 'pre_remove() { printf "victim-pre\\n"; }\npost_remove() { printf "victim-post\\n"; }\n')!
	}
	directory := os.join_path(result.root, 'usr/share/libalpm/hooks')
	os.mkdir_all(directory)!
	command := if scenario in ['abort', 'ignored-pre-failure'] {
		'/bin/sh -c "printf \'pre-failure\\n\'; exit 5"'
	} else {
		'/bin/sh -c \'while IFS= read -r target; do printf "pre-hook:%s\\n" "$target"; done\''
	}
	extra_pre := if scenario == 'abort' { 'AbortOnFail\nNeedsTargets' } else { 'NeedsTargets' }
	os.write_file(os.join_path(directory, '10-pre.hook'), hook('PreTransaction', 'Package', 'app', command, extra_pre))!
	post_command := if scenario == 'post-failure' {
		'/bin/sh -c "printf \'post-failure\\n\'; exit 8"'
	} else {
		'/bin/sh -c "printf \'post-hook\\n\'"'
	}
	os.write_file(os.join_path(directory, '20-post.hook'), hook('PostTransaction', 'Path', 'usr/bin/app', post_command, ''))!
	return result
}

fn source_commit(fixture installfixtures.Fixture, scenario string, mut trace Trace) !bool {
	handle := alpm.initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	trace.reference = handle
	handle.option_add_cachedir(fixture.cache)!
	handle.option_set_logfile(os.join_path(os.dir(fixture.db), 'actions.log'))!
	handle.option_set_eventcb(source_event, &trace)!
	if scenario == 'noextract-hook' {
		handle.option_add_no_extract('usr/share/libalpm/hooks/30-installed.hook')!
	}
	mut flags := alpm.TransFlag.no_deps | .no_conflicts
	if scenario == 'no-hooks' { flags.set(.no_hooks) }
	if scenario == 'no-scriptlet' { flags.set(.no_scriptlet) }
	if scenario == 'db-only' { flags.set(.db_only) }
	handle.trans_init(flags)!
	defer { handle.trans_release() or { eprintln(err) } }
	if scenario == 'remove-victim' {
		db := handle.get_localdb()!
		handle.remove_pkg(db.get_pkg('victim') or { return error('missing victim') })!
	}
	for path in fixture.archives { handle.add_pkg(handle.pkg_load(path, 1, 0)!)! }
	handle.trans_prepare()!.free()
	result := handle.trans_commit() or {
		assert handle.errno() == .trans_hook_failed
		return false
	}
	result.free()
	return true
}

fn native_commit(fixture installfixtures.Fixture, scenario string, mut trace Trace) !bool {
	mut handle := engine.initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	trace.native = handle
	handle.add_string_list(.cache_dirs, fixture.cache)!
	handle.set_string_option(.logfile, os.join_path(os.dir(fixture.db), 'actions.log'))!
	handle.set_commit_callback(native_event, &trace)!
	if scenario == 'noextract-hook' {
		handle.add_string_list(.no_extract, 'usr/share/libalpm/hooks/30-installed.hook')!
	}
	mut flags := engine.TransactionFlag.no_deps | .no_conflicts
	if scenario == 'no-hooks' { flags.set(.no_hooks) }
	if scenario == 'no-scriptlet' { flags.set(.no_scriptlet) }
	if scenario == 'db-only' { flags.set(.db_only) }
	handle.start_transaction(flags)!
	defer { handle.release_transaction() or { eprintln(err) } }
	if scenario == 'remove-victim' {
		mut db := handle.local_database()!
		handle.remove_package(db.get_pkg('victim') or { return error('missing victim') })!
	}
	for path in fixture.archives { handle.add_package(handle.load_package(path, true, 0)!)! }
	assert handle.prepare_transaction()!.success
	handle.commit_transaction() or {
		assert err.code() == int(engine.Errno.trans_hook_failed)
		return false
	}
	return true
}

fn run() ! {
	if os.args.len != 3 || os.readlink('/proc/self/ns/mnt')! == os.args[2] {
		return error('requires a private mount namespace')
	}
	assert os.setenv('LC_ALL', 'C', true) == 0
	assert os.setenv('SOURCE_DATE_EPOCH', '1700000000', true) == 0
	runtime := processfixtures.create(os.join_path(os.args[1], 'runtime'))!
	for scenario in ['fresh', 'upgrade', 'reinstall', 'downgrade', 'db-only', 'no-hooks', 'no-scriptlet',
		'abort', 'ignored-pre-failure', 'post-failure', 'scriptlet-failure', 'interrupt-last',
		'interrupt-first', 'installed-hook', 'noextract-hook', 'remove-victim'] {
		reference := fixture(runtime, os.join_path(os.args[1], scenario, 'reference'), scenario)!
		native := fixture(runtime, os.join_path(os.args[1], scenario, 'native'), scenario)!
		mut expected := Trace{ root: reference.root, logfile: os.join_path(os.dir(reference.db), 'actions.log'), interrupt: scenario.starts_with('interrupt-') }
		mut actual := Trace{ root: native.root, logfile: os.join_path(os.dir(native.db), 'actions.log'), interrupt: scenario.starts_with('interrupt-') }
		assert native_commit(native, scenario, mut actual)! == source_commit(reference, scenario, mut expected)!, scenario
		expected.capture_actions()
		actual.capture_actions()
		assert actual.items == expected.items, '${scenario}\nnative: ${actual.items}\nreference: ${expected.items}'
		expected_log := action_records(os.join_path(os.dir(reference.db), 'actions.log'), reference.root)!
		actual_log := action_records(os.join_path(os.dir(native.db), 'actions.log'), native.root)!
		assert actual_log == expected_log, '${scenario}\nnative log: ${actual_log}\nreference log: ${expected_log}'
		assert installfixtures.snapshot(native.root)! == installfixtures.snapshot(reference.root)!, scenario
		assert installfixtures.snapshot(native.db)! == installfixtures.snapshot(reference.db)!, scenario
		assert !actual.items.any(it.contains('unexpected-old-remove'))
		if scenario == 'interrupt-first' {
			assert 'output:ldconfig\n' !in actual.items
		}
		if scenario == 'interrupt-last' {
			assert 'output:ldconfig\n' in actual.items
		}
	}
	println('16 native/libalpm installation extension comparisons verified')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn action_records(path string, root string) ![]string {
	if !os.exists(path) { return []string{} }
	return os.read_lines(path)!.map(it.all_after('] ').replace(root, 'ROOT'))
}

fn (mut trace Trace) capture_actions() {
	lines := action_records(trace.logfile, trace.root) or {
		assert false, err.msg()
		return
	}
	assert lines.len >= trace.action_count
	for line in lines[trace.action_count..] { trace.items << 'action:' + line }
	trace.action_count = lines.len
}
