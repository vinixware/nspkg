module coracle

import nspkg.engine
import nspkg as facade
import nspkg.tests.archivefixtures
import os

#include "@DIR/../reference_log.h"

type QueryLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, QueryLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

fn query_entry(name string, version string, fields string) archivefixtures.Entry {
	return archivefixtures.Entry{ name: '${name}-${version}/desc', text: '%GROUPS%\ndesktop\n\n' + fields }
}

struct QueryAnswers {
mut:
	allowed bool
	trace   []string
	logs    []string
}

fn query_reference_log(context voidptr, level u32, message &u8) {
	if level != 2 { return }
	mut answers := unsafe { &QueryAnswers(context) }
	answers.logs << unsafe { cstring_to_vstring(message) }
}

fn query_public_log(context voidptr, level facade.LogLevel, message &u8) {
	query_reference_log(context, u32(level), message)
}

fn query_native_log(context voidptr, level engine.LogLevel, message string) {
	if level != .warning { return }
	mut answers := unsafe { &QueryAnswers(context) }
	answers.logs << message
}

fn query_reference_question(context voidptr, question &Question) {
	mut answers := unsafe { &QueryAnswers(context) }
	assert unsafe { question.type_ } == .install_ignorepkg
	answers.trace << unsafe { question.install_ignorepkg.pkg }.get_name()
	mut result := unsafe { &QuestionAny(question) }
	result.answer = i32(answers.allowed)
}

fn query_native_question(context voidptr, pkg &engine.Package) bool {
	mut answers := unsafe { &QueryAnswers(context) }
	answers.trace << pkg.name
	return answers.allowed
}

fn query_public_question(context voidptr, question &facade.Question) {
	mut answers := unsafe { &QueryAnswers(context) }
	assert unsafe { question.type_ } == .install_ignorepkg
	answers.trace << unsafe { question.install_ignorepkg.pkg }.get_name()
	mut result := unsafe { &facade.QuestionAny(question) }
	result.answer = i32(answers.allowed)
}

fn test_native_reverse_group_and_new_version_queries_match_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-dependency-query-parity-${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'sync'))!
	os.mkdir_all(os.join_path(dir, 'local'))!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
	consumer_fields := '%DEPENDS%\nvirtual>=2\n\n%OPTDEPENDS%\nvirtual>=2: integration\n\n'
	for entry in [query_entry('pkg', '1-1', ''),
		query_entry('provider', '1-1', '%PROVIDES%\nvirtual=2\n\n'),
		query_entry('consumer', '1-1', consumer_fields)] {
		path := os.join_path(dir, 'local', entry.name)
		os.mkdir_all(os.dir(path))!
		os.write_file(path, entry.text)!
	}
	archivefixtures.write(os.join_path(dir, 'sync', 'core.db'), [
		query_entry('a', '1-1', consumer_fields),
		query_entry('provider', '1-1', '%PROVIDES%\nvirtual=2\n\n'),
		query_entry('pkg', '1-1', ''),
	], false)!
	archivefixtures.write(os.join_path(dir, 'sync', 'extra.db'), [
		query_entry('a', '3-1', consumer_fields),
		query_entry('z-consumer', '1-1', consumer_fields),
		query_entry('pkg', '3-1', ''),
	], false)!
	old := initialize('/', dir)!
	defer { old.release() or { eprintln(err) } }
	ref_local := old.get_localdb()!
	ref_core := old.register_syncdb('core', 0)!
	ref_extra := old.register_syncdb('extra', 0)!
	mut ref_dbs := old.get_syncdbs()!
	mut native := engine.initialize('/', dir)!
	defer { native.release() or { eprintln(err) } }
	mut local := native.local_database()!
	mut core := native.register_syncdb('core', 0)!
	mut extra := native.register_syncdb('extra', 0)!
	public := facade.initialize('/', dir)!
	defer { public.release() or { eprintln(err) } }
	public_local := public.get_localdb()!
	public_core := public.register_syncdb('core', 0)!
	public_extra := public.register_syncdb('extra', 0)!
	mut public_dbs := public.get_syncdbs()!
	mut public_view := public_dbs
	mut reference_view := ref_dbs
	assert public_view.dbs().map(it.get_name()) == reference_view.dbs().map(it.get_name())
	mut public_groups := public_core.get_groupcache() or { return error('public groups missing') }
	mut reference_groups := ref_core.get_groupcache() or { return error('C groups missing') }
	assert public_groups.groups().map(it.get_name()) == reference_groups.groups().map(it.get_name())
	local_provider := local.get_pkg('provider') or { return error('native local provider missing') }
	ref_local_provider := ref_local.get_pkg('provider') or { return error('C local provider missing') }
	assert native.reverse_dependencies(local_provider, false)! == ref_local_provider.compute_required_by()
	assert native.reverse_dependencies(local_provider, true)! == ref_local_provider.compute_optional_for()
	public_local_provider := public_local.get_pkg('provider') or { return error('public local provider missing') }
	assert public_local_provider.compute_required_by() == ref_local_provider.compute_required_by()
	assert public_local_provider.compute_optional_for() == ref_local_provider.compute_optional_for()
	sync_provider := core.get_pkg('provider') or { return error('native sync provider missing') }
	ref_sync_provider := ref_core.get_pkg('provider') or { return error('C sync provider missing') }
	assert native.reverse_dependencies(sync_provider, false)! == ['a', 'z-consumer']
	assert native.reverse_dependencies(sync_provider, false)! == ref_sync_provider.compute_required_by()
	assert native.reverse_dependencies(sync_provider, true)! == ref_sync_provider.compute_optional_for()
	public_sync_provider := public_core.get_pkg('provider') or { return error('public sync provider missing') }
	assert public_sync_provider.compute_required_by() == ref_sync_provider.compute_required_by()
	assert public_sync_provider.compute_optional_for() == ref_sync_provider.compute_optional_for()
	info := 'pkgname = file-provider\npkgver = 1-1\nprovides = virtual=2\n'
	file_path := os.join_path(dir, 'file-provider.pkg.tar')
	archivefixtures.write(file_path, [archivefixtures.Entry{ name: '.PKGINFO', text: info }], false)!
	ref_file := old.pkg_load(file_path, 1, 0)!
	defer { ref_file.free_pkg() or { eprintln(err) } }
	mut file := engine.parse_pkginfo(info)!
	assert native.reverse_dependencies(&file, false)! == ref_file.compute_required_by()
	assert native.reverse_dependencies(&file, true)! == ref_file.compute_optional_for()
	public_file := public.pkg_load(file_path, 1, 0)!
	defer { public_file.free_pkg() or { eprintln(err) } }
	assert public_file.compute_required_by() == ref_file.compute_required_by()
	assert public_file.compute_optional_for() == ref_file.compute_optional_for()
	core.set_usage(0)!
	extra.set_usage(0)!
	assert C.oracle_alpm_db_set_usage(ref_core, 0) == 0
	assert C.oracle_alpm_db_set_usage(ref_extra, 0) == 0
	public_core.set_usage(unsafe { facade.DBUsage(0) })!
	public_extra.set_usage(unsafe { facade.DBUsage(0) })!
	installed := local.get_pkg('pkg') or { return error('native installed pkg missing') }
	ref_installed := ref_local.get_pkg('pkg') or { return error('C installed pkg missing') }
	assert engine.find_new_version(installed, [core, extra]) == none
	assert C.oracle_alpm_sync_get_new_version(ref_installed, ref_dbs) == unsafe { nil }
	public_installed := public_local.get_pkg('pkg') or { return error('public installed package missing') }
	assert public_dbs.sync_get_new_version(public_installed) == unsafe { nil }
	mut reversed := &List(unsafe { nil })
	assert (&reversed).append(ref_extra) != unsafe { nil }
	assert (&reversed).append(ref_core) != unsafe { nil }
	assert (engine.find_new_version(installed, [extra, core]) or { return error('native upgrade missing') }).version == C.oracle_alpm_sync_get_new_version(ref_installed, reversed).get_version()
	mut public_reversed := &facade.List(unsafe { nil })
	assert (&public_reversed).append(public_extra) != unsafe { nil }
	assert (&public_reversed).append(public_core) != unsafe { nil }
	public_upgrade := public_reversed.sync_get_new_version(public_installed)
	assert public_upgrade != unsafe { nil }
	assert public_upgrade.get_version() == C.oracle_alpm_sync_get_new_version(ref_installed, reversed).get_version()
	public_reversed.free()
	reversed.free()
	mut ref_answers := &QueryAnswers{}
	mut native_answers := &QueryAnswers{}
	mut public_answers := &QueryAnswers{}
	old.option_set_questioncb(query_reference_question, ref_answers)!
	native.set_dependency_questions(engine.DependencyQuestions{ context: native_answers, install_ignored: query_native_question })!
	public.option_set_questioncb(query_public_question, public_answers)!
	log_state := C.v_alpm_reference_log_install(old, query_reference_log, ref_answers)
	defer { C.v_alpm_reference_log_remove(old, log_state) }
	public.option_set_logcb_line(query_public_log, public_answers)!
	native.set_log_callback(query_native_log, native_answers)!
	for ignored in [false, true] {
		if ignored {
			old.option_add_ignore_pkg('pkg')!
			native.add_string_list(.ignore_packages, 'pkg')!
			public.option_add_ignore_pkg('pkg')!
		}
		for needed in [false, true] {
			assert C.oracle_alpm_trans_init(old, C.ALPM_TRANS_FLAG_NOLOCK | if needed {
				C.ALPM_TRANS_FLAG_NEEDED
			} else {
				0
			}) == 0
			mut flags := facade.TransFlag.nolock
			if needed { flags |= .needed }
			public.trans_init(flags)!
			for allowed in [false, true] {
				ref_answers.allowed = allowed
				ref_answers.trace = []string{}
				native_answers.allowed = allowed
				native_answers.trace = []string{}
				public_answers.allowed = allowed
				public_answers.trace = []string{}
				ref_answers.logs = []string{}
				native_answers.logs = []string{}
				public_answers.logs = []string{}
				mut reference := ref_dbs.find_group_pkgs('desktop')
				actual := native.find_group_packages([core, extra], 'desktop', needed)!
				want := reference.pkgs().map('${it.get_name()}|${it.get_version()}')
				assert actual.map('${it.name}|${it.version}') == want
				mut public_result := public_dbs.find_group_pkgs('desktop')
				assert public_result.pkgs().map('${it.get_name()}|${it.get_version()}') == want, '${ignored}/${needed}/${allowed}'
				public_result.free()
				assert native_answers.trace == ref_answers.trace
				assert public_answers.trace == ref_answers.trace
				assert native_answers.logs == ref_answers.logs
				assert public_answers.logs == ref_answers.logs
				assert ref_answers.logs.len == if needed { 2 } else { 0 }
				reference.free()
			}
			old.trans_release()!
			public.trans_release()!
		}
	}
	for db in [ref_core, ref_extra] {
		assert C.oracle_alpm_db_set_usage(db, C.ALPM_DB_USAGE_ALL) == 0
	}
	core.set_usage(15)!
	extra.set_usage(15)!
	public_core.set_usage(facade.db_usage_all)!
	public_extra.set_usage(facade.db_usage_all)!
	for allowed in [false, true] {
		for specification in ['pkg', 'pkg>=2', 'virtual>=2', 'virtual>2', 'a', 'absent'] {
			ref_answers.allowed = allowed
			native_answers.allowed = allowed
			public_answers.allowed = allowed
			ref_answers.trace = []string{}
			native_answers.trace = []string{}
			public_answers.trace = []string{}
			ref_answers.logs = []string{}
			native_answers.logs = []string{}
			public_answers.logs = []string{}
			mut expected, actual, facade_result := '<none>', '<none>', '<none>'
			mut expected_code, actual_code, facade_code := 0, 0, 0
			if candidate := old.find_dbs_satisfier(ref_dbs, specification) {
				expected_code = int(old.errno())
				db := candidate.get_db()!
				expected = '${candidate.get_name()}|${candidate.get_version()}|${db.get_name()}'
			} else {
				expected_code = int(old.errno())
			}
			if candidate := native.find_database_satisfier([core, extra], specification) {
				actual_code = int(native.errno())
				db := candidate.owner_database()!
				actual = '${candidate.name}|${candidate.version}|${db.name}'
			} else {
				actual_code = int(native.errno())
			}
			if candidate := public.find_dbs_satisfier(public_dbs, specification) {
				facade_code = int(public.errno())
				db := candidate.get_db()!
				facade_result = '${candidate.get_name()}|${candidate.get_version()}|${db.get_name()}'
			} else {
				facade_code = int(public.errno())
			}
			assert actual == expected && actual_code == expected_code, '${specification}/${allowed}: ${actual}:${actual_code} != ${expected}:${expected_code}'
			assert facade_result == expected && facade_code == expected_code, '${specification}/${allowed}: ${facade_result}:${facade_code} != ${expected}:${expected_code}'
			assert native_answers.trace == ref_answers.trace
			assert public_answers.trace == ref_answers.trace
			assert native_answers.logs == ref_answers.logs
			assert public_answers.logs == ref_answers.logs
		}
	}
}
