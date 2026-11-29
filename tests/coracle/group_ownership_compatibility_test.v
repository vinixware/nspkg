module coracle

import nspkg as facade
import nspkg.tests.archivefixtures
import os

#include "@DIR/../reference_log.h"

$if gcboehm ? {
	#include <gc/gc.h>
}

fn C.GC_gcollect()

type GroupOwnerLog = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, GroupOwnerLog, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

struct GroupOwnerTrace {
mut:
	items []string
}

struct GroupOwnerContext {
	index          int
	allowed        bool
	trace          &GroupOwnerTrace
	expected_owner voidptr
}

fn group_owner_log(context voidptr, level u32, message &u8) {
	if level != 2 { return }
	state := unsafe { &GroupOwnerContext(context) }
	mut trace := unsafe { state.trace }
	trace.items << 'warning:${state.index}:' + unsafe { tos_clone(message) }
}

fn group_owner_public_log(context voidptr, level facade.LogLevel, message &u8) {
	group_owner_log(context, u32(level), message)
}

fn group_owner_question(context voidptr, question &Question) {
	state := unsafe { &GroupOwnerContext(context) }
	assert unsafe { question.type_ } == .install_ignorepkg
	pkg := unsafe { question.install_ignorepkg.pkg }
	if state.expected_owner != unsafe { nil } {
		assert voidptr(pkg.get_handle()) == state.expected_owner
	}
	mut trace := unsafe { state.trace }
	trace.items << 'question:${state.index}:${pkg.get_name()}:${pkg.get_version()}'
	mut result := unsafe { &QuestionAny(question) }
	result.answer = i32(state.allowed)
}

fn group_owner_public_question(context voidptr, question &facade.Question) {
	state := unsafe { &GroupOwnerContext(context) }
	assert unsafe { question.type_ } == .install_ignorepkg
	pkg := unsafe { question.install_ignorepkg.pkg }
	if state.expected_owner != unsafe { nil } {
		assert voidptr(pkg.get_handle()) == state.expected_owner
	}
	mut trace := unsafe { state.trace }
	trace.items << 'question:${state.index}:${pkg.get_name()}:${pkg.get_version()}'
	mut result := unsafe { &facade.QuestionAny(question) }
	result.answer = i32(state.allowed)
}

fn group_owner_fixture(base string) ! {
	for index in 0 .. 2 {
		root := os.join_path(base, index.str())
		os.mkdir_all(os.join_path(root, 'sync'))!
		os.mkdir_all(os.join_path(root, 'local'))!
		os.write_file(os.join_path(root, 'local/ALPM_DB_VERSION'), '9\n')!
		names := if index == 0 { ['a', 'shared'] } else { ['b', 'shared'] }
		mut entries := []archivefixtures.Entry{}
		for name in names {
			version := if name == 'shared' && index == 1 { '2-1' } else { '1-1' }
			text := '%NAME%\n${name}\n\n%VERSION%\n${version}\n\n%GROUPS%\ntools\n\n' + if name == 'a' {
				'%CONFLICTS%\nb\n\n'
			} else {
				''
			}
			path := os.join_path(root, 'local', '${name}-${version}', 'desc')
			os.mkdir_all(os.dir(path))!
			os.write_file(path, text)!
			entries << archivefixtures.Entry{ name: '${name}-${version}/desc', text: text }
		}
		repo := if index == 0 { 'first' } else { 'second' }
		archivefixtures.write(os.join_path(root, 'sync', repo + '.db'), entries, false)!
	}
}

fn group_owner_reference(base string, needed []bool, ignores []bool, allowed bool, release_first bool) ![]string {
	first := initialize('/', os.join_path(base, '0'))!
	mut first_alive := true
	defer { if first_alive { first.release() or { eprintln(err) } } }
	second := initialize('/', os.join_path(base, '1'))!
	defer { second.release() or { eprintln(err) } }
	mut trace := &GroupOwnerTrace{}
	first_context := &GroupOwnerContext{ index: 0, allowed: allowed, trace: trace }
	second_context := &GroupOwnerContext{ index: 1, allowed: allowed, trace: trace }
	state0 := C.v_alpm_reference_log_install(first, group_owner_log, first_context)
	mut first_log_live := true
	defer { if first_log_live { C.v_alpm_reference_log_remove(first, state0) } }
	state1 := C.v_alpm_reference_log_install(second, group_owner_log, second_context)
	defer { C.v_alpm_reference_log_remove(second, state1) }
	first.option_set_questioncb(group_owner_question, first_context)!
	second.option_set_questioncb(group_owner_question, second_context)!
	if ignores[0] { first.option_add_ignore_pkg('shared')! }
	if ignores[1] { second.option_add_ignore_pkg('shared')! }
	db0 := first.register_syncdb('first', 0)!
	db1 := second.register_syncdb('second', 0)!
	first.trans_init(if needed[0] { TransFlag.nolock | .needed } else { TransFlag.nolock })!
	mut first_transaction := true
	defer { if first_transaction { first.trans_release() or { eprintln(err) } } }
	second.trans_init(if needed[1] { TransFlag.nolock | .needed } else { TransFlag.nolock })!
	defer { second.trans_release() or { eprintln(err) } }
	mut dbs := &List(unsafe { nil })
	assert (&dbs).append(db0) != unsafe { nil }
	assert (&dbs).append(db1) != unsafe { nil }
	defer { dbs.free() }
	mut result := dbs.find_group_pkgs('tools')
	defer { result.free() }
	if release_first {
		first.trans_release()!
		first_transaction = false
		C.v_alpm_reference_log_remove(first, state0)
		first_log_live = false
		first.release()!
		first_alive = false
	}
	for pkg in result.pkgs() {
		owner := pkg.get_handle()
		db := pkg.get_db()!
		index := if voidptr(owner) == voidptr(first) {
			0
		} else if voidptr(owner) == voidptr(second) {
			1
		} else {
			-1
		}
		identity := (index == 0 && voidptr(db) == voidptr(db0)) || (index == 1 && voidptr(db) == voidptr(db1))
		trace.items << 'package:${index}:${db.get_name()}:${pkg.get_name()}:${pkg.get_version()}:${identity}'
	}
	return trace.items
}

fn group_owner_public(base string, needed []bool, ignores []bool, allowed bool, release_first bool) ![]string {
	first := facade.initialize('/', os.join_path(base, '0'))!
	mut first_alive := true
	defer { if first_alive { first.release() or { eprintln(err) } } }
	second := facade.initialize('/', os.join_path(base, '1'))!
	defer { second.release() or { eprintln(err) } }
	mut trace := &GroupOwnerTrace{}
	first_context := &GroupOwnerContext{ index: 0, allowed: allowed, trace: trace }
	second_context := &GroupOwnerContext{ index: 1, allowed: allowed, trace: trace }
	first.option_set_logcb_line(group_owner_public_log, first_context)!
	second.option_set_logcb_line(group_owner_public_log, second_context)!
	first.option_set_questioncb(group_owner_public_question, first_context)!
	second.option_set_questioncb(group_owner_public_question, second_context)!
	if ignores[0] { first.option_add_ignore_pkg('shared')! }
	if ignores[1] { second.option_add_ignore_pkg('shared')! }
	db0 := first.register_syncdb('first', 0)!
	db1 := second.register_syncdb('second', 0)!
	first.trans_init(if needed[0] {
		facade.TransFlag.nolock | .needed
	} else {
		facade.TransFlag.nolock
	})!
	mut first_transaction := true
	defer { if first_transaction { first.trans_release() or { eprintln(err) } } }
	second.trans_init(if needed[1] {
		facade.TransFlag.nolock | .needed
	} else {
		facade.TransFlag.nolock
	})!
	defer { second.trans_release() or { eprintln(err) } }
	mut dbs := &facade.List(unsafe { nil })
	assert (&dbs).append(db0) != unsafe { nil }
	assert (&dbs).append(db1) != unsafe { nil }
	defer { dbs.free() }
	mut result := dbs.find_group_pkgs('tools')
	defer { result.free() }
	if release_first {
		first.trans_release()!
		first_transaction = false
		first.release()!
		first_alive = false
		$if gcboehm ? {
			C.GC_gcollect()
		}
	}
	for pkg in result.pkgs() {
		owner := pkg.get_handle()
		db := pkg.get_db()!
		index := if voidptr(owner) == voidptr(first) {
			0
		} else if voidptr(owner) == voidptr(second) {
			1
		} else {
			-1
		}
		identity := (index == 0 && voidptr(db) == voidptr(db0)) || (index == 1 && voidptr(db) == voidptr(db1))
		trace.items << 'package:${index}:${db.get_name()}:${pkg.get_name()}:${pkg.get_version()}:${identity}'
	}
	return trace.items
}

fn test_group_queries_use_each_database_owner() ! {
	root := os.join_path(os.vtmp_dir(), 'alpm-group-owners-${os.getpid()}')
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or { eprintln(err) } }
	group_owner_fixture(root)!
	mut mismatches := []string{}
	for mode in 0 .. 32 {
		needed := [mode & 1 != 0, mode & 2 != 0]
		ignores := [mode & 4 != 0, mode & 8 != 0]
		allowed := mode & 16 != 0
		expected := group_owner_reference(root, needed, ignores, allowed, false)!
		actual := group_owner_public(root, needed, ignores, allowed, false)!
		if actual != expected {
			mismatches << '${mode}:\n${actual}\n!=\n${expected}'
		}
	}
	assert mismatches.len == 0, mismatches[..int_min(4, mismatches.len)].join('\n')
	// the returned list owns its nodes; a package from the other handle stays live.
	expected := group_owner_reference(root, [true, false], [false, false], false, true)!
	actual := group_owner_public(root, [true, false], [false, false], false, true)!
	assert actual == expected, '${actual}\n!=\n${expected}'
	assert actual.count(it.starts_with('package:1:second:b:')) == 1
}

fn test_foreign_query_results_keep_canonical_package_views() ! {
	root := os.join_path(os.vtmp_dir(), 'alpm-query-owners-${os.getpid()}')
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or { eprintln(err) } }
	group_owner_fixture(root)!
	first := initialize('/', os.join_path(root, '0'))!
	defer { first.release() or { eprintln(err) } }
	second := initialize('/', os.join_path(root, '1'))!
	defer { second.release() or { eprintln(err) } }
	public_first := facade.initialize('/', os.join_path(root, '0'))!
	defer { public_first.release() or { eprintln(err) } }
	public_second := facade.initialize('/', os.join_path(root, '1'))!
	defer { public_second.release() or { eprintln(err) } }
	db0 := first.register_syncdb('first', 0)!
	db1 := second.register_syncdb('second', 0)!
	public_db0 := public_first.register_syncdb('first', 0)!
	public_db1 := public_second.register_syncdb('second', 0)!
	mut databases := &List(unsafe { nil })
	assert (&databases).append(db1) != unsafe { nil }
	defer { databases.free() }
	mut public_databases := &facade.List(unsafe { nil })
	assert (&public_databases).append(public_db1) != unsafe { nil }
	defer { public_databases.free() }
	mut expected_trace := &GroupOwnerTrace{}
	mut actual_trace := &GroupOwnerTrace{}
	context := &GroupOwnerContext{ index: 0, allowed: true, trace: expected_trace, expected_owner: second }
	public_context := &GroupOwnerContext{ index: 0, allowed: true, trace: actual_trace, expected_owner: public_second }
	first.option_set_questioncb(group_owner_question, context)!
	public_first.option_set_questioncb(group_owner_public_question, public_context)!
	first.option_add_ignore_pkg('b')!
	public_first.option_add_ignore_pkg('b')!
	expected := first.find_dbs_satisfier(databases, 'b') or { return error('missing C satisfier') }
	actual := public_first.find_dbs_satisfier(public_databases, 'b') or { return error('missing public satisfier') }
	assert voidptr(expected.get_handle()) == voidptr(second)
	assert voidptr(actual.get_handle()) == voidptr(public_second)
	public_b := public_db1.get_pkg('b') or { return error('missing public b') }
	assert voidptr(actual) == voidptr(public_b)
	assert voidptr(actual.get_db()!) == voidptr(public_db1)
	assert actual_trace.items == expected_trace.items
	assert actual_trace.items == ['question:0:b:1-1']
	if _ := first.add_pkg(expected) {
		assert false
	} else {
		assert err.code() == int(Errno.wrong_args)
	}
	if _ := public_first.add_pkg(actual) {
		assert false
	} else {
		assert err.code() == int(facade.Errno.wrong_args)
	}
	local0 := first.get_localdb()!
	public_local0 := public_first.get_localdb()!
	installed := local0.get_pkg('shared') or { return error('missing C installed package') }
	public_installed := public_local0.get_pkg('shared') or { return error('missing public installed package') }
	upgrade := databases.sync_get_new_version(installed)
	public_upgrade := public_databases.sync_get_new_version(public_installed)
	assert upgrade != unsafe { nil } && public_upgrade != unsafe { nil }
	assert voidptr(upgrade.get_handle()) == voidptr(second)
	assert voidptr(public_upgrade.get_handle()) == voidptr(public_second)
	assert upgrade.get_version() == public_upgrade.get_version()
	public_shared := public_db1.get_pkg('shared') or { return error('missing public shared') }
	assert voidptr(public_upgrade) == voidptr(public_shared)
	mut packages := &List(unsafe { nil })
	reference_a := db0.get_pkg('a') or { return error('missing C a') }
	assert (&packages).append(reference_a) != unsafe { nil }
	assert (&packages).append(expected) != unsafe { nil }
	defer { packages.free() }
	mut public_packages := &facade.List(unsafe { nil })
	public_a := public_db0.get_pkg('a') or { return error('missing public a') }
	assert (&public_packages).append(public_a) != unsafe { nil }
	assert (&public_packages).append(public_b) != unsafe { nil }
	defer { public_packages.free() }
	conflicts := first.checkconflicts(packages)
	defer { conflicts.free() }
	public_conflicts := public_first.checkconflicts(public_packages)
	defer { public_conflicts.free() }
	assert conflicts.count() == 1 && public_conflicts.count() == 1
	conflict := unsafe { &Conflict(conflicts.data) }
	defer { conflict.free() }
	public_conflict := unsafe { &facade.Conflict(public_conflicts.data) }
	defer { public_conflict.free() }
	assert voidptr(conflict.package1.get_handle()) == voidptr(first)
	assert voidptr(conflict.package2.get_handle()) == voidptr(second)
	assert voidptr(public_conflict.package1) == voidptr(public_a)
	assert voidptr(public_conflict.package2) == voidptr(public_b)
	assert public_conflict.reason.compute_string() == conflict.reason.compute_string()
}
