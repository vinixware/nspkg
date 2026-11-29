module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.localefixtures
import os

#include "@DIR/../reference_log.h"
#include <locale.h>
#include <libintl.h>

type RemovalLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, RemovalLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)
fn C.setlocale(i32, &char) &char
fn C.bindtextdomain(const_domain &char, const_directory &char) &char

struct RemovalLogResult {
mut:
	success  bool
	code     int
	items    []string
	states   []int
	targets  []string
	problems []string
}

struct RemovalLogTrace {
	reenter bool
	old     &Handle        = unsafe { nil }
	public  &facade.Handle = unsafe { nil }
mut:
	native &engine.Handle = unsafe { nil }
	names  map[u64]string
	result RemovalLogResult
}

fn (trace &RemovalLogTrace) state() int {
	if trace.old != unsafe { nil } { return int(trace.old.errno()) }
	if trace.public != unsafe { nil } { return int(trace.public.errno()) }
	return int(trace.native.errno())
}

fn (mut trace RemovalLogTrace) record(message string) {
	trace.result.items << message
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

fn removal_reference_log(context voidptr, level u32, message &u8) {
	if level !in [u32(1), 2] { return }
	mut trace := unsafe { &RemovalLogTrace(context) }
	trace.record('log:${level}:' + unsafe { tos_clone(message) })
}

fn removal_public_log(context voidptr, level facade.LogLevel, message &u8) {
	removal_reference_log(context, u32(level), message)
}

fn removal_native_log(context voidptr, level engine.LogLevel, message string) {
	if level !in [.warning, .error] { return }
	mut trace := unsafe { &RemovalLogTrace(context) }
	trace.record('log:${u32(level)}:${message}')
}

fn removal_reference_event(context voidptr, value &Event) {
	mut trace := unsafe { &RemovalLogTrace(context) }
	match unsafe { value.type_ } {
		.checkdeps_start { trace.record('check:start') }
		.checkdeps_done { trace.record('check:done') }
		.optdep_removal {
			event := unsafe { value.optdep_removal }
			name := trace.names[u64(voidptr(event.pkg))] or { panic('unknown C optional-dependency owner') }
			trace.record('optional:${name}:${event.optdep.compute_string()}')
		}
		else {
			assert false, 'unexpected removal prepare event'
		}
	}
}

fn removal_public_event(context voidptr, value &facade.Event) {
	removal_reference_event(context, unsafe { &Event(value) })
}

fn removal_native_event(context voidptr, value engine.PreparationEvent) {
	mut trace := unsafe { &RemovalLogTrace(context) }
	match value.kind {
		.check_dependencies_start { trace.record('check:start') }
		.check_dependencies_done { trace.record('check:done') }
		.optional_dependency_removed {
			trace.record('optional:${value.package.name}:${value.dependency.compute_string()}')
		}
		else {
			assert false, 'unexpected native removal prepare event'
		}
	}
}

fn removal_log_fixture(path string) ! {
	os.mkdir_all(os.join_path(path, 'local'))!
	os.write_file(os.join_path(path, 'local', 'ALPM_DB_VERSION'), '9\n')!
	for name, dependencies in {
		'base':      []string{}
		'shared':    ['base']
		'top':       ['shared']
		'consumer':  ['virtual>=2']
		'broken':    ['already-missing']
		'optional':  []string{}
		'leaf':      []string{}
		'cycle-a':   ['cycle-b']
		'cycle-b':   ['cycle-a']
		'cycle-top': ['cycle-a']
	} {
		entry := os.join_path(path, 'local', '${name}-1-1')
		os.mkdir_all(entry)!
		provides := if name == 'base' { '%PROVIDES%\nvirtual=2\n\n' } else { '' }
		optional := if name == 'optional' {
			'%OPTDEPENDS%\nvirtual>=2: integration\nleaf\n\n'
		} else {
			''
		}
		reason := if name in ['base', 'shared', 'leaf', 'cycle-a', 'cycle-b'] { 1 } else { 0 }
		os.write_file(os.join_path(entry, 'desc'), '%NAME%\n${name}\n\n%VERSION%\n1-1\n\n%REASON%\n${reason}\n\n%DEPENDS%\n${dependencies.join('\n')}\n\n${provides}${optional}')!
		os.write_file(os.join_path(entry, 'files'), '')!
	}
}

fn removal_log_reference(path string, catalog string, flags int, targets []string, reenter bool) !RemovalLogResult {
	handle := initialize('/', path)!
	defer { handle.release() or { eprintln(err) } }
	db := handle.get_localdb()!
	mut trace := &RemovalLogTrace{ old: handle, reenter: reenter }
	mut cache := db.get_pkgcache() or { return error('missing C cache') }
	for pkg in cache.pkgs() { trace.names[u64(voidptr(pkg))] = pkg.get_name() }
	assert C.oracle_alpm_trans_init(handle, flags) == 0
	defer { handle.trans_release() or { eprintln(err) } }
	for name in targets {
		handle.remove_pkg(db.get_pkg(name) or { return error('missing C target') })!
	}
	adapter := C.v_alpm_reference_log_install(handle, removal_reference_log, trace)
	defer { C.v_alpm_reference_log_remove(handle, adapter) }
	handle.option_set_eventcb(removal_reference_event, trace)!
	C.bindtextdomain(c'libalpm', unsafe { &char(catalog.str) })
	problems, failure := handle.trans_prepare_problems()
	trace.result.success = failure == none
	trace.result.code = int(handle.errno())
	trace.result.problems = problems.map('${it.target}|${it.depend}|${it.causing}')
	mut pending := handle.trans_get_remove()
	trace.result.targets = pending.pkgs().map(it.get_name())
	return trace.result
}

fn removal_log_public(path string, catalog string, flags int, targets []string, reenter bool) !RemovalLogResult {
	handle := facade.initialize('/', path)!
	defer { handle.release() or { eprintln(err) } }
	db := handle.get_localdb()!
	mut trace := &RemovalLogTrace{ public: handle, reenter: reenter }
	mut cache := db.get_pkgcache() or { return error('missing public cache') }
	for pkg in cache.pkgs() { trace.names[u64(voidptr(pkg))] = pkg.get_name() }
	handle.trans_init(unsafe { facade.TransFlag(flags) })!
	defer { handle.trans_release() or { eprintln(err) } }
	for name in targets {
		handle.remove_pkg(db.get_pkg(name) or { return error('missing public target') })!
	}
	handle.option_set_logcb_line(removal_public_log, trace)!
	handle.option_set_eventcb(removal_public_event, trace)!
	C.bindtextdomain(c'libalpm', unsafe { &char(catalog.str) })
	problems, failure := handle.trans_prepare_problems()
	trace.result.success = failure == none
	trace.result.code = int(handle.errno())
	trace.result.problems = problems.map('${it.target}|${it.depend}|${it.causing}')
	mut pending := handle.trans_get_remove()
	trace.result.targets = pending.pkgs().map(it.get_name())
	return trace.result
}

fn removal_log_native(path string, catalog string, flags int, targets []string, reenter bool) !RemovalLogResult {
	mut handle := engine.initialize('/', path)!
	defer { handle.release() or { eprintln(err) } }
	mut db := handle.local_database()!
	mut trace := &RemovalLogTrace{ native: handle, reenter: reenter }
	handle.start_transaction(unsafe { engine.TransactionFlag(flags) })!
	defer { handle.release_transaction() or { eprintln(err) } }
	for name in targets {
		handle.remove_package(db.get_pkg(name) or { return error('missing native target') })!
	}
	handle.set_log_callback(removal_native_log, trace)!
	handle.set_preparation_callback(removal_native_event, trace)!
	C.bindtextdomain(c'libalpm', unsafe { &char(catalog.str) })
	prepared := handle.prepare_transaction()!
	trace.result.success = prepared.success
	trace.result.code = int(handle.errno())
	trace.result.problems = prepared.missing.map('${it.target}|${it.dependency.compute_string()}|${it.causing_package}')
	trace.result.targets = handle.transaction_remove()!.map(it.name)
	return trace.result
}

fn test_removal_messages_events_and_error_state_match_c_flag_matrix() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-removal-logs-${os.getpid()}')
	removal_log_fixture(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	previous_locale := unsafe { tos_clone(C.setlocale(C.LC_ALL, nil)) }
	previous_domain := unsafe { tos_clone(C.bindtextdomain(c'libalpm', nil)) }
	previous_language := os.getenv_opt('LANGUAGE')
	defer {
		C.setlocale(C.LC_ALL, unsafe { &char(previous_locale.str) })
		C.bindtextdomain(c'libalpm', unsafe { &char(previous_domain.str) })
		if language := previous_language {
			os.setenv('LANGUAGE', language, true)
		} else {
			os.unsetenv('LANGUAGE')
		}
	}
	catalog := os.join_path(base, 'catalog')
	localefixtures.write(os.join_path(catalog, 'zz/LC_MESSAGES/libalpm.mo'), {
		'removing %s from target list\n': 'zz: retaining %s\n'
	})!
	os.setenv('LANGUAGE', 'zz', true)
	bits := [C.ALPM_TRANS_FLAG_NODEPS, C.ALPM_TRANS_FLAG_CASCADE, C.ALPM_TRANS_FLAG_RECURSE,
		C.ALPM_TRANS_FLAG_RECURSEALL, C.ALPM_TRANS_FLAG_UNNEEDED, C.ALPM_TRANS_FLAG_NODEPVERSION]
	mut failures := []string{}
	for locale in ['C', 'en_US.UTF-8'] {
		if C.setlocale(C.LC_ALL, unsafe { &char(locale.str) }) == unsafe { nil } { continue }
		for combination in 0 .. 64 {
			mut flags := int(C.ALPM_TRANS_FLAG_NOLOCK)
			for bit, mask in bits { if combination & (1 << bit) != 0 { flags |= mask } }
			for targets in [['top'], ['base'], ['leaf'], ['base', 'shared'], ['cycle-top']] {
				for reenter in [false, true] {
					expected := removal_log_reference(base, catalog, flags, targets, reenter)!
					public := removal_log_public(base, catalog, flags, targets, reenter)!
					native := removal_log_native(base, catalog, flags, targets, reenter)!
					if public != expected || native != expected {
						failures << '${locale}/${combination}/${targets}/${reenter}:\n${public}\n${native}\n!= ${expected}'
					}
				}
			}
		}
	}
	assert failures.len == 0, failures[..int_min(5, failures.len)].join('\n')
}

struct RemovalRecordTrace {
	entry   string
	reenter bool
mut:
	old       &Handle        = unsafe { nil }
	public    &facade.Handle = unsafe { nil }
	native    &engine.Handle = unsafe { nil }
	logs      []string
	injected  bool
	completed bool
}

fn removal_record_event(context voidptr, value &Event) {
	mut trace := unsafe { &RemovalRecordTrace(context) }
	if unsafe { value.type_ } == .package_operation_done {
		os.chmod(trace.entry, 0o500) or { panic(err) }
		trace.injected = true
	}
	if unsafe { value.type_ } == .transaction_done { trace.completed = true }
}

fn removal_record_public_event(context voidptr, value &facade.Event) {
	removal_record_event(context, unsafe { &Event(value) })
}

fn removal_record_native_event(context voidptr, value engine.CommitEvent) {
	mut trace := unsafe { &RemovalRecordTrace(context) }
	if value.kind == .package_remove_done {
		os.chmod(trace.entry, 0o500) or { panic(err) }
		trace.injected = true
	}
	if value.kind == .transaction_done { trace.completed = true }
}

fn removal_record_log(context voidptr, level u32, message &u8) {
	if level != 1 { return }
	text := unsafe { tos_clone(message) }
	if !text.starts_with('could not remove database entry ') { return }
	mut trace := unsafe { &RemovalRecordTrace(context) }
	trace.logs << text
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

fn removal_record_public_log(context voidptr, level facade.LogLevel, message &u8) {
	removal_record_log(context, u32(level), message)
}

fn removal_record_native_log(context voidptr, level engine.LogLevel, message string) {
	removal_record_log(context, u32(level), message.str)
}

fn test_database_removal_failure_logs_match_c_without_native_false_success() ! {
	if C.geteuid() == 0 { return }
	base := os.join_path(os.vtmp_dir(), 'alpm-removal-record-error-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for reenter in [false, true] {
		mut expected := []string{}
		for backend in ['reference', 'public', 'core'] {
			root := os.join_path(base, reenter.str(), backend, 'root')
			dbpath := os.join_path(base, reenter.str(), backend, 'db')
			entry := os.join_path(dbpath, 'local', 'app-1-1')
			os.mkdir_all(root)!
			os.mkdir_all(entry)!
			defer { os.chmod(entry, 0o755) or { eprintln(err) } }
			os.write_file(os.join_path(dbpath, 'local', 'ALPM_DB_VERSION'), '9\n')!
			os.write_file(os.join_path(entry, 'desc'), '%NAME%\napp\n\n%VERSION%\n1-1\n\n')!
			os.write_file(os.join_path(entry, 'files'), '')!
			mut trace := &RemovalRecordTrace{ entry: entry, reenter: reenter }
			mut success := true
			mut retained := false
			mut code := 0
			if backend == 'reference' {
				handle := initialize(root, dbpath)!
				defer { handle.release() or { eprintln(err) } }
				trace.old = handle
				db := handle.get_localdb()!
				handle.trans_init(.db_only | .no_deps | .no_hooks | .no_scriptlet)!
				defer { handle.trans_release() or { eprintln(err) } }
				handle.remove_pkg(db.get_pkg('app') or { return error('missing reference app') })!
				handle.trans_prepare()!.free()
				handle.option_set_eventcb(removal_record_event, trace)!
				adapter := C.v_alpm_reference_log_install(handle, removal_record_log, trace)
				defer { C.v_alpm_reference_log_remove(handle, adapter) }
				handle.trans_commit() or { success = false }
				code = int(handle.errno())
				retained = db.get_pkg('app') != none
			} else if backend == 'public' {
				handle := facade.initialize(root, dbpath)!
				defer { handle.release() or { eprintln(err) } }
				trace.public = handle
				db := handle.get_localdb()!
				handle.trans_init(.db_only | .no_deps | .no_hooks | .no_scriptlet)!
				defer { handle.trans_release() or { eprintln(err) } }
				handle.remove_pkg(db.get_pkg('app') or { return error('missing public app') })!
				handle.trans_prepare()!.free()
				handle.option_set_eventcb(removal_record_public_event, trace)!
				handle.option_set_logcb_line(removal_record_public_log, trace)!
				handle.trans_commit() or {
					success = false
					assert err.code() == int(facade.Errno.db_remove)
				}
				code = int(handle.errno())
				retained = db.get_pkg('app') != none
			} else {
				mut handle := engine.initialize(root, dbpath)!
				defer { handle.release() or { eprintln(err) } }
				trace.native = handle
				mut db := handle.local_database()!
				handle.start_transaction(.db_only | .no_deps | .no_hooks | .no_scriptlet)!
				defer { handle.release_transaction() or { eprintln(err) } }
				handle.remove_package(db.get_pkg('app') or { return error('missing core app') })!
				assert handle.prepare_transaction()!.success
				handle.set_commit_callback(removal_record_native_event, trace)!
				handle.set_log_callback(removal_record_native_log, trace)!
				handle.commit_transaction() or {
					success = false
					assert err.code() == int(engine.Errno.db_remove)
				}
				code = int(handle.errno())
				retained = db.get_pkg('app') != none
			}
			assert trace.injected
			assert os.is_file(os.join_path(entry, 'desc'))
			if backend == 'reference' {
				assert success && !retained && trace.completed
				expected = trace.logs.clone()
				assert expected == ['could not remove database entry app-1-1\n']
			} else {
				// retain the native guard against discarding a cache record after a disk failure.
				assert !success && retained && !trace.completed
				assert code == int(engine.Errno.db_remove)
				assert trace.logs == expected
			}
		}
	}
}
