module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import nspkg.tests.localefixtures
import os

#include "@DIR/../reference_log.h"
#include <locale.h>
#include <libintl.h>

type ResolutionLog = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, ResolutionLog, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)
fn C.setlocale(i32, &char) &char
fn C.bindtextdomain(const_domain &char, const_directory &char) &char

struct ResolutionPkg {
	name      string
	version   string = '1-1'
	depends   []string
	provides  []string
	conflicts []string
	replaces  []string
	groups    []string
}

struct ResolutionCase {
	name           string
	local          []ResolutionPkg
	core           []ResolutionPkg
	extra          []ResolutionPkg
	add            []string
	remove         []string
	ignored        []string
	ignored_groups []string
	upgrade        bool
	downgrade      bool
	accept         bool
	no_deps        bool
}

struct ResolutionResult {
mut:
	success  bool = true
	code     int
	items    []string
	states   []int
	add      []string
	remove   []string
	problems []string
}

struct ResolutionTrace {
	reenter bool
	accept  bool
	old     &Handle        = unsafe { nil }
	public  &facade.Handle = unsafe { nil }
mut:
	native &engine.Handle = unsafe { nil }
	result ResolutionResult
}

fn (trace &ResolutionTrace) state() int {
	if trace.old != unsafe { nil } { return int(trace.old.errno()) }
	if trace.public != unsafe { nil } { return int(trace.public.errno()) }
	return int(trace.native.errno())
}

fn (mut trace ResolutionTrace) record(item string) {
	trace.result.items << item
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

fn resolution_reference_log(context voidptr, level u32, message &u8) {
	if level !in [u32(1), 2] { return }
	mut trace := unsafe { &ResolutionTrace(context) }
	trace.record('log:${level}:' + unsafe { tos_clone(message) })
}

fn resolution_public_log(context voidptr, level facade.LogLevel, message &u8) {
	resolution_reference_log(context, u32(level), message)
}

fn resolution_native_log(context voidptr, level engine.LogLevel, message string) {
	if level !in [.error, .warning] { return }
	mut trace := unsafe { &ResolutionTrace(context) }
	trace.record('log:${u32(level)}:${message}')
}

fn resolution_reference_question(context voidptr, value &Question) {
	mut trace := unsafe { &ResolutionTrace(context) }
	trace.record('question:${unsafe { value.type_ }.str()}')
	mut answer := unsafe { &QuestionAny(value) }
	answer.answer = if unsafe { value.type_ } == .select_provider { 0 } else { i32(trace.accept) }
}

fn resolution_public_question(context voidptr, value &facade.Question) {
	resolution_reference_question(context, unsafe { &Question(value) })
}

fn resolution_native_ignore(context voidptr, _ &engine.Package) bool {
	mut trace := unsafe { &ResolutionTrace(context) }
	trace.record('question:install_ignorepkg')
	return trace.accept
}

fn resolution_native_provider(context voidptr, _ engine.Dependency, _ []&engine.Package) int {
	mut trace := unsafe { &ResolutionTrace(context) }
	trace.record('question:select_provider')
	return 0
}

fn resolution_native_skip(context voidptr, _ []&engine.Package) bool {
	mut trace := unsafe { &ResolutionTrace(context) }
	trace.record('question:remove_pkgs')
	return trace.accept
}

fn resolution_native_conflict(context voidptr, _ engine.PackageConflict) bool {
	mut trace := unsafe { &ResolutionTrace(context) }
	trace.record('question:conflict_pkg')
	return trace.accept
}

fn resolution_native_replace(context voidptr, _ &engine.Package, _ &engine.Package, _ &engine.Database) bool {
	mut trace := unsafe { &ResolutionTrace(context) }
	trace.record('question:replace_pkg')
	return trace.accept
}

fn resolution_desc(pkg ResolutionPkg, local bool) string {
	mut text := '%NAME%\n${pkg.name}\n\n%VERSION%\n${pkg.version}\n\n'
	if !local { text += '%FILENAME%\n${pkg.name}-${pkg.version}.pkg.tar\n\n%CSIZE%\n32\n\n' }
	for label, values in {
		'DEPENDS':   pkg.depends
		'PROVIDES':  pkg.provides
		'CONFLICTS': pkg.conflicts
		'REPLACES':  pkg.replaces
		'GROUPS':    pkg.groups
	} {
		if values.len > 0 { text += '%${label}%\n' + values.join('\n') + '\n\n' }
	}
	return text
}

fn resolution_fixture(path string, spec ResolutionCase) ! {
	os.mkdir_all(os.join_path(path, 'local'))!
	os.mkdir_all(os.join_path(path, 'sync'))!
	os.write_file(os.join_path(path, 'local', 'ALPM_DB_VERSION'), '9\n')!
	for pkg in spec.local {
		entry := os.join_path(path, 'local', '${pkg.name}-${pkg.version}')
		os.mkdir_all(entry)!
		os.write_file(os.join_path(entry, 'desc'), resolution_desc(pkg, true))!
		os.write_file(os.join_path(entry, 'files'), '%FILES%\n\n')!
	}
	for repo, packages in {
		'core':  spec.core
		'extra': spec.extra
	} {
		archivefixtures.write(os.join_path(path, 'sync', '${repo}.db'), packages.map(archivefixtures.Entry{ name: '${it.name}-${it.version}/desc', text: resolution_desc(it, false) }), false)!
	}
}

fn resolution_reference(path string, catalog string, spec ResolutionCase, reenter bool) !ResolutionResult {
	handle := initialize('/', path)!
	defer { handle.release() or { eprintln(err) } }
	core := handle.register_syncdb('core', 0)!
	extra := handle.register_syncdb('extra', 0)!
	for pattern in spec.ignored { handle.option_add_ignore_pkg(pattern)! }
	for pattern in spec.ignored_groups { handle.option_add_ignore_group(pattern)! }
	mut flags := TransFlag.nolock
	if spec.no_deps { flags |= .no_deps }
	handle.trans_init(flags)!
	defer { handle.trans_release() or { eprintln(err) } }
	for name in spec.add {
		db := if name.starts_with('extra/') { extra } else { core }
		handle.add_pkg(db.get_pkg(name.all_after_last('/')) or { return error('missing C target ${name}') })!
	}
	for name in spec.remove {
		handle.remove_pkg(handle.get_localdb()!.get_pkg(name) or { return error('missing C removal') })!
	}
	mut trace := &ResolutionTrace{ old: handle, accept: spec.accept, reenter: reenter }
	adapter := C.v_alpm_reference_log_install(handle, resolution_reference_log, trace)
	defer { C.v_alpm_reference_log_remove(handle, adapter) }
	handle.option_set_questioncb(resolution_reference_question, trace)!
	C.bindtextdomain(c'libalpm', unsafe { &char(catalog.str) })
	if spec.upgrade {
		handle.sync_sysupgrade(spec.downgrade) or { trace.result.success = false }
		trace.result.code = int(handle.errno())
	} else {
		mut data := &List(unsafe { nil })
		trace.result.success = C.oracle_alpm_trans_prepare(handle, &data) == 0
		trace.result.code = int(handle.errno())
		for node := data; node != unsafe { nil }; node = node.next {
			if trace.result.code == int(Errno.unsatisfied_deps) {
				missing := unsafe { &DepMissing(node.data) }
				trace.result.problems << '${cstring_to_vstring_or_none(missing.target)}|${missing.depend.compute_string()}|${cstring_to_vstring_or_none(missing.causingpkg)}'
				missing.free()
			} else if trace.result.code == int(Errno.conflicting_deps) {
				conflict := unsafe { &Conflict(node.data) }
				trace.result.problems << '${conflict.package1.get_name()}|${conflict.reason.compute_string()}|${conflict.package2.get_name()}'
				conflict.free()
			} else {
				assert false, 'unexpected C prepare data'
			}
		}
		data.free()
	}
	mut add := handle.trans_get_add()
	mut remove := handle.trans_get_remove()
	trace.result.add = add.pkgs().map(it.get_name())
	trace.result.remove = remove.pkgs().map(it.get_name())
	return trace.result
}

fn resolution_public(path string, catalog string, spec ResolutionCase, reenter bool) !ResolutionResult {
	handle := facade.initialize('/', path)!
	defer { handle.release() or { eprintln(err) } }
	core := handle.register_syncdb('core', 0)!
	extra := handle.register_syncdb('extra', 0)!
	for pattern in spec.ignored { handle.option_add_ignore_pkg(pattern)! }
	for pattern in spec.ignored_groups { handle.option_add_ignore_group(pattern)! }
	mut flags := facade.TransFlag.nolock
	if spec.no_deps { flags |= .no_deps }
	handle.trans_init(flags)!
	defer { handle.trans_release() or { eprintln(err) } }
	for name in spec.add {
		db := if name.starts_with('extra/') { extra } else { core }
		handle.add_pkg(db.get_pkg(name.all_after_last('/')) or { return error('missing V target ${name}') })!
	}
	for name in spec.remove {
		handle.remove_pkg(handle.get_localdb()!.get_pkg(name) or { return error('missing V removal') })!
	}
	mut trace := &ResolutionTrace{ public: handle, accept: spec.accept, reenter: reenter }
	handle.option_set_logcb_line(resolution_public_log, trace)!
	handle.option_set_questioncb(resolution_public_question, trace)!
	C.bindtextdomain(c'libalpm', unsafe { &char(catalog.str) })
	if spec.upgrade {
		handle.sync_sysupgrade(spec.downgrade) or { trace.result.success = false }
		trace.result.code = int(handle.errno())
	} else {
		problems, failure := handle.trans_prepare_problems()
		trace.result.success = failure == none
		trace.result.code = int(handle.errno())
		trace.result.problems = problems.map('${it.target}|${it.depend}|${it.causing}')
	}
	mut add := handle.trans_get_add()
	mut remove := handle.trans_get_remove()
	trace.result.add = add.pkgs().map(it.get_name())
	trace.result.remove = remove.pkgs().map(it.get_name())
	return trace.result
}

fn resolution_native(path string, catalog string, spec ResolutionCase, reenter bool) !ResolutionResult {
	mut handle := engine.initialize('/', path)!
	defer { handle.release() or { eprintln(err) } }
	mut core := handle.register_syncdb('core', 0)!
	handle.register_syncdb('extra', 0)!
	for pattern in spec.ignored { handle.add_string_list(.ignore_packages, pattern)! }
	for pattern in spec.ignored_groups { handle.add_string_list(.ignore_groups, pattern)! }
	mut flags := engine.TransactionFlag.nolock
	if spec.no_deps { flags.set(.no_deps) }
	handle.start_transaction(flags)!
	defer { handle.release_transaction() or { eprintln(err) } }
	for name in spec.add {
		mut db := if name.starts_with('extra/') { handle.sync_databases()![1] } else { core }
		handle.add_package(db.get_pkg(name.all_after_last('/')) or { return error('missing engine target ${name}') })!
	}
	for name in spec.remove {
		mut db := handle.local_database()!
		handle.remove_package(db.get_pkg(name) or { return error('missing engine removal') })!
	}
	mut trace := &ResolutionTrace{ native: handle, accept: spec.accept, reenter: reenter }
	handle.set_log_callback(resolution_native_log, trace)!
	handle.set_dependency_questions(engine.DependencyQuestions{ context: trace, install_ignored: resolution_native_ignore, select_provider: resolution_native_provider, skip_unresolvable: resolution_native_skip, remove_conflict: resolution_native_conflict, replace_package: resolution_native_replace })!
	C.bindtextdomain(c'libalpm', unsafe { &char(catalog.str) })
	if spec.upgrade {
		handle.plan_system_upgrade(spec.downgrade) or { trace.result.success = false }
		trace.result.code = int(handle.errno())
	} else {
		prepared := handle.prepare_transaction()!
		trace.result.success = prepared.success
		trace.result.code = int(handle.errno())
		for missing in prepared.missing {
			trace.result.problems << '${missing.target}|${missing.dependency.compute_string()}|${missing.causing_package}'
		}
		for conflict in prepared.conflicts {
			trace.result.problems << '${conflict.package1.name}|${conflict.reason.compute_string()}|${conflict.package2.name}'
		}
	}
	trace.result.add = handle.transaction_add()!.map(it.name)
	trace.result.remove = handle.transaction_remove()!.map(it.name)
	return trace.result
}

fn resolution_cases() []ResolutionCase {
	local := ResolutionPkg{ name: 'pkg', version: '2-1', groups: ['held'] }
	mut cases := []ResolutionCase{}
	for version in ['1-1', '2-1', '3-1'] {
		for ignored in ['', 'pkg', 'group'] {
			for downgrade in [false, true] {
				cases << ResolutionCase{
					name:           'literal-${version}-${ignored}-${downgrade}'
					local:          [local]
					core:           [ResolutionPkg{ name: 'pkg', version: version }]
					ignored:        if ignored == 'pkg' {
						['pkg']
					} else {
						[]string{}
					}
					ignored_groups: if ignored == 'group' { ['held'] } else { []string{} }
					upgrade:        true
					downgrade:      downgrade
				}
			}
		}
	}
	for accept in [false, true] {
		cases << ResolutionCase{ name: 'replacement-${accept}', local: [local], core: [ResolutionPkg{ name: 'new', replaces: ['pkg'] }], upgrade: true, accept: accept }
		cases << ResolutionCase{ name: 'replacement-ignored-${accept}', local: [local], core: [ResolutionPkg{ name: 'new', replaces: ['pkg'] }], ignored: ['new'], upgrade: true, accept: accept }
		cases << ResolutionCase{ name: 'replacement-other-repo-${accept}', local: [local], core: [ResolutionPkg{ name: 'new', replaces: ['pkg'] }], extra: [ResolutionPkg{ name: 'new' }], add: ['extra/new'], upgrade: true, accept: accept }
		cases << ResolutionCase{ name: 'missing-${accept}', core: [ResolutionPkg{ name: 'app', depends: ['absent>=2'] }], add: ['app'], accept: accept }
		cases << ResolutionCase{
			name:   'nested-${accept}'
			core:   [
				ResolutionPkg{ name: 'app', depends: ['dep'] },
				ResolutionPkg{ name: 'dep', depends: ['absent'] },
			]
			add:    ['app']
			accept: accept
		}
		cases << ResolutionCase{
			name:    'ignored-literal-${accept}'
			core:    [
				ResolutionPkg{ name: 'app', depends: ['dep'] },
				ResolutionPkg{ name: 'dep' },
			]
			ignored: ['dep']
			add:     ['app']
			accept:  accept
		}
		cases << ResolutionCase{
			name:    'ignored-provider-${accept}'
			core:    [
				ResolutionPkg{ name: 'app', depends: ['virtual'] },
				ResolutionPkg{ name: 'dep', provides: ['virtual'] },
			]
			ignored: ['dep']
			add:     ['app']
			accept:  accept
		}
		cases << ResolutionCase{ name: 'outer-conflict-${accept}', local: [ResolutionPkg{ name: 'old' }], core: [ResolutionPkg{ name: 'app', conflicts: ['old'] }], add: ['app'], no_deps: true, accept: accept }
		cases << ResolutionCase{
			name:   'multiple-missing-${accept}'
			core:   [ResolutionPkg{
				name:    'app'
				depends: [
					'absent',
					'other>=2',
				]
			}]
			add:    ['app']
			accept: accept
		}
		cases << ResolutionCase{
			name:   'already-resolved-after-failure-${accept}'
			core:   [
				ResolutionPkg{ name: 'app', depends: ['dep'] },
				ResolutionPkg{ name: 'bad', depends: ['absent'] },
				ResolutionPkg{ name: 'dep' },
			]
			add:    ['app', 'bad', 'dep']
			accept: accept
		}
		cases << ResolutionCase{
			name:    'ignored-both-repositories-${accept}'
			core:    [
				ResolutionPkg{ name: 'app', depends: ['dep'] },
				ResolutionPkg{ name: 'dep' },
			]
			extra:   [ResolutionPkg{ name: 'dep', version: '2-1' }]
			ignored: ['dep']
			add:     ['app']
			accept:  accept
		}
	}
	cases << ResolutionCase{
		name:    'inner-conflict'
		core:    [
			ResolutionPkg{ name: 'app', conflicts: ['second'] },
			ResolutionPkg{ name: 'second' },
		]
		add:     ['app', 'second']
		no_deps: true
	}
	cases << ResolutionCase{
		name:    'inner-provider-conflict'
		core:    [
			ResolutionPkg{ name: 'app', conflicts: ['second'], provides: ['second'] },
			ResolutionPkg{ name: 'second' },
		]
		add:     ['app', 'second']
		no_deps: true
	}
	cases << ResolutionCase{
		name: 'provider-question'
		core: [
			ResolutionPkg{ name: 'app', depends: ['virtual'] },
			ResolutionPkg{ name: 'first', provides: ['virtual'] },
			ResolutionPkg{ name: 'second', provides: ['virtual'] },
		]
		add:  ['app']
	}
	cases << ResolutionCase{ name: 'already-added', local: [local], core: [ResolutionPkg{ name: 'pkg', version: '3-1' }], add: ['pkg'], upgrade: true }
	cases << ResolutionCase{ name: 'already-removed', local: [local], core: [ResolutionPkg{ name: 'pkg', version: '3-1' }], remove: ['pkg'], upgrade: true }
	return cases
}

fn test_resolution_warnings_questions_and_error_state_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-resolution-log-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	catalog := os.join_path(base, 'catalog')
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
	localefixtures.write(os.join_path(catalog, 'zz/LC_MESSAGES/libalpm.mo'), {
		'%s: ignoring package upgrade (%s => %s)\n':                             'zz: upgrade %3$s / %2$s / %1$s\n'
		'%s: ignoring package downgrade (%s => %s)\n':                           'zz: ignored downgrade %3$s / %2$s / %1$s\n'
		'%s: downgrading from version %s to version %s\n':                       'zz: downgrade %3$s / %2$s / %1$s\n'
		'%s: local (%s) is newer than %s (%s)\n':                                'zz: newer %4$s / %3$s / %2$s / %1$s\n'
		'ignoring package replacement (%s-%s => %s-%s)\n':                       'zz: replacement %4$s / %3$s / %2$s / %1$s\n'
		'cannot replace %s by %s\n':                                             'zz: cannot replace %2$s / %1$s\n'
		'ignoring package %s-%s\n':                                              'zz: ignore %2$s / %1$s\n'
		'cannot resolve "%s", a dependency of "%s"\n':                           'zz: unresolved %2$s / %1$s\n'
		'unresolvable package conflicts detected\n':                             'zz: conflicts\n'
		"removing '%s-%s' from target list because it conflicts with '%s-%s'\n": 'zz: target conflict %4$s / %3$s / %2$s / %1$s\n'
	})!
	os.setenv('LANGUAGE', 'zz', true)
	mut mismatches := []string{}
	for locale in ['C', 'en_US.UTF-8'] {
		if C.setlocale(C.LC_ALL, unsafe { &char(locale.str) }) == unsafe { nil } { continue }
		for spec in resolution_cases() {
			for reenter in [false, true] {
				path := os.join_path(base, locale, spec.name, reenter.str())
				resolution_fixture(path, spec)!
				expected := resolution_reference(path, catalog, spec, reenter)!
				actual := resolution_public(path, catalog, spec, reenter)!
				native := resolution_native(path, catalog, spec, reenter)!
				if actual != expected || native != expected {
					mismatches << '${spec.name}/${reenter}: ${actual}\n${native}\n!= ${expected}'
				}
			}
		}
	}
	assert mismatches.len == 0, mismatches[..int_min(8, mismatches.len)].join('\n')
}

fn test_ignore_checks_preserve_caller_and_package_owner_errors_like_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-ignore-owner-errors-${os.getpid()}')
	resolution_fixture(base, ResolutionCase{ core: [ResolutionPkg{ name: 'pkg', groups: ['held'] }] })!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	for mode in ['pkg', 'group', 'none'] {
		for caller_error in [false, true] {
			for owner_error in [false, true] {
				mut results := [][]int{}
				for backend in ['reference', 'public', 'core'] {
					if backend == 'reference' {
						caller := initialize('/', base)!
						defer { caller.release() or { eprintln(err) } }
						owner := initialize('/', base)!
						defer { owner.release() or { eprintln(err) } }
						pkg := owner.register_syncdb('core', 0)!.get_pkg('pkg') or { return error('missing C ignored package') }
						if mode == 'pkg' { caller.option_add_ignore_pkg('pkg')! }
						if mode == 'group' { caller.option_add_ignore_group('held')! }
						if caller_error {
							if _ := caller.register_syncdb('', 0) {
								assert false
							}
						}
						if owner_error {
							if _ := owner.register_syncdb('', 0) {
								assert false
							}
						}
						value := caller.pkg_should_ignore(pkg)
						results << [value, int(caller.errno()), int(owner.errno())]
					} else if backend == 'public' {
						caller := facade.initialize('/', base)!
						defer { caller.release() or { eprintln(err) } }
						owner := facade.initialize('/', base)!
						defer { owner.release() or { eprintln(err) } }
						pkg := owner.register_syncdb('core', 0)!.get_pkg('pkg') or { return error('missing V ignored package') }
						if mode == 'pkg' { caller.option_add_ignore_pkg('pkg')! }
						if mode == 'group' { caller.option_add_ignore_group('held')! }
						if caller_error {
							if _ := caller.register_syncdb('', 0) {
								assert false
							}
						}
						if owner_error {
							if _ := owner.register_syncdb('', 0) {
								assert false
							}
						}
						value := caller.pkg_should_ignore(pkg)
						results << [value, int(caller.errno()), int(owner.errno())]
					} else {
						mut caller := engine.initialize('/', base)!
						defer { caller.release() or { eprintln(err) } }
						mut owner := engine.initialize('/', base)!
						defer { owner.release() or { eprintln(err) } }
						mut db := owner.register_syncdb('core', 0)!
						mut pkg := db.get_pkg('pkg') or { return error('missing core ignored package') }
						if mode == 'pkg' { caller.add_string_list(.ignore_packages, 'pkg')! }
						if mode == 'group' { caller.add_string_list(.ignore_groups, 'held')! }
						if caller_error {
							if _ := caller.register_syncdb('', 0) {
								assert false
							}
						}
						if owner_error {
							if _ := owner.register_syncdb('', 0) {
								assert false
							}
						}
						value := int(caller.should_ignore(mut pkg)!)
						results << [value, int(caller.errno()), int(owner.errno())]
					}
				}
				assert results[1] == results[0] && results[2] == results[0], '${mode}/${caller_error}/${owner_error}: ${results}'
			}
		}
	}
}
