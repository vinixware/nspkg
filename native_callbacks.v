// translate native values into the existing callback payloads for their duration.
module nspkg

import nspkg.engine

fn (handle &Handle) install_native_callbacks() ! {
	mut core := handle.native_handle()!
	core.set_signature_questions(engine.SignatureQuestions{ context: handle, import_key: native_import })!
	core.set_transaction_questions(engine.TransactionQuestions{ context: handle, corrupted_package: native_corrupted })!
}

fn (handle &Handle) native_dependency_questions() engine.DependencyQuestions {
	return engine.DependencyQuestions{
		context:           handle
		install_ignored:   native_ignored
		select_provider:   native_provider
		skip_unresolvable: native_unresolvable
		remove_conflict:   native_conflict
		replace_package:   native_replace
	}
}

fn (handle &Handle) native_event(event &Event) {
	if voidptr(handle.eventcb) != unsafe { nil } { handle.eventcb(handle.eventctx, event) }
}

fn (handle &Handle) native_question(mut question Question) {
	if voidptr(handle.questioncb) != unsafe { nil } {
		handle.questioncb(handle.questionctx, &question)
	}
}

fn native_preparation(context voidptr, value engine.PreparationEvent) {
	handle := unsafe { &Handle(context) }
	kind := match value.kind {
		.check_dependencies_start { EventType.checkdeps_start }
		.check_dependencies_done { EventType.checkdeps_done }
		.resolve_dependencies_start { EventType.resolvedeps_start }
		.resolve_dependencies_done { EventType.resolvedeps_done }
		.conflicts_start { EventType.interconflicts_start }
		.conflicts_done { EventType.interconflicts_done }
		.optional_dependency_removed { EventType.optdep_removal }
	}
	if value.kind == .optional_dependency_removed {
		dependency := dep_from_string(value.dependency.compute_string())
		defer { dependency.free() }
		event := Event{ optdep_removal: EventOptDepRemoval{ type_: kind, pkg: handle.native_package(value.package), optdep: dependency } }
		handle.native_event(&event)
	} else {
		event := Event{ any: EventAny{ type_: kind } }
		handle.native_event(&event)
	}
}

fn native_commit(context voidptr, value engine.CommitEvent) {
	handle := unsafe { &Handle(context) }
	kind := match value.kind {
		.transaction_start { EventType.transaction_start }
		.transaction_done { EventType.transaction_done }
		.package_remove_start, .package_install_start { EventType.package_operation_start }
		.package_remove_done, .package_install_done { EventType.package_operation_done }
		.pacsave_created { EventType.pacsave_created }
		.pacnew_created { EventType.pacnew_created }
		.scriptlet_info { EventType.scriptlet_info }
		.hook_start { EventType.hook_start }
		.hook_done { EventType.hook_done }
		.hook_run_start { EventType.hook_run_start }
		.hook_run_done { EventType.hook_run_done }
		.file_conflicts_start { EventType.fileconflicts_start }
		.file_conflicts_done { EventType.fileconflicts_done }
		.keyring_start { EventType.keyring_start }
		.keyring_done { EventType.keyring_done }
		.key_download_start { EventType.key_download_start }
		.key_download_done { EventType.key_download_done }
		.integrity_start { EventType.integrity_start }
		.integrity_done { EventType.integrity_done }
		.load_start { EventType.load_start }
		.load_done { EventType.load_done }
		.diskspace_start { EventType.diskspace_start }
		.diskspace_done { EventType.diskspace_done }
	}
	old := handle.native_package(value.old_package)
	new := handle.native_package(value.new_package)
	match value.kind {
		.package_remove_start, .package_remove_done, .package_install_start, .package_install_done {
			event := Event{ package_operation: EventPackageOperation{ type_: kind, operation: unsafe { PackageOperation(value.operation) }, oldpkg: old, newpkg: new } }
			handle.native_event(&event)
		}
		.pacnew_created {
			event := Event{ pacnew_created: EventPacnewCreated{ type_: kind, from_noupgrade: i32(value.from_no_upgrade), oldpkg: old, newpkg: new, file: value.file.str } }
			handle.native_event(&event)
		}
		.pacsave_created {
			event := Event{ pacsave_created: EventPacsaveCreated{ type_: kind, oldpkg: old, file: value.file.str } }
			handle.native_event(&event)
		}
		.scriptlet_info {
			event := Event{ scriptlet_info: EventScriptletInfo{ type_: kind, line: value.line.str } }
			handle.native_event(&event)
		}
		.hook_start, .hook_done {
			event := Event{ hook: EventHook{ type_: kind, when: unsafe { HookWhen(value.when) } } }
			handle.native_event(&event)
		}
		.hook_run_start, .hook_run_done {
			event := Event{
				hook_run: EventHookRun{
					type_:    kind
					name:     value.name.str
					desc:     if value.has_description {
						value.description.str
					} else {
						unsafe { nil }
					}
					position: uint(value.position)
					total:    uint(value.total)
				}
			}
			handle.native_event(&event)
		}
		else {
			event := Event{ any: EventAny{ type_: kind } }
			handle.native_event(&event)
		}
	}
}

fn native_progress(context voidptr, value engine.CommitProgress) {
	handle := unsafe { &Handle(context) }
	if voidptr(handle.progresscb) == unsafe { nil } { return }
	kind := match value.kind {
		.add { Progress.add_start }
		.upgrade { Progress.upgrade_start }
		.downgrade { Progress.downgrade_start }
		.reinstall { Progress.reinstall_start }
		.remove { Progress.remove_start }
		.file_conflicts { Progress.conflicts_start }
		.diskspace { Progress.diskspace_start }
		.integrity { Progress.integrity_start }
		.load { Progress.load_start }
		.keyring { Progress.keyring_start }
	}
	handle.progresscb(handle.progressctx, kind, value.package.str, i32(value.percent), uint(value.total), uint(value.current))
}

fn native_retrieval(context voidptr, value engine.RetrievalEvent) {
	handle := unsafe { &Handle(context) }
	kind := match value.kind {
		.database_missing { EventType.database_missing }
		.db_retrieve_start { EventType.db_retrieve_start }
		.db_retrieve_done { EventType.db_retrieve_done }
		.db_retrieve_failed { EventType.db_retrieve_failed }
		.pkg_retrieve_start { EventType.pkg_retrieve_start }
		.pkg_retrieve_done { EventType.pkg_retrieve_done }
		.pkg_retrieve_failed { EventType.pkg_retrieve_failed }
	}
	if value.kind == .database_missing {
		event := Event{ database_missing: EventDatabaseMissing{ type_: kind, dbname: value.database.str } }
		handle.native_event(&event)
	} else if value.kind == .pkg_retrieve_start {
		event := Event{ pkg_retrieve: EventPkgRetrieve{ type_: kind, num: uint(value.packages), total_size: value.total_size } }
		handle.native_event(&event)
	} else {
		event := Event{ any: EventAny{ type_: kind } }
		handle.native_event(&event)
	}
}

fn native_download(context voidptr, value engine.DownloadEvent) {
	handle := unsafe { &Handle(context) }
	if voidptr(handle.dlcb) == unsafe { nil } { return }
	match value.kind {
		.init {
			event := DownloadEventInit{ optional: i32(value.optional) }
			handle.dlcb(handle.dlctx, value.filename.str, .init, &event)
		}
		.progress {
			event := DownloadEventProgress{ downloaded: value.downloaded, total: value.total }
			handle.dlcb(handle.dlctx, value.filename.str, .progress, &event)
		}
		.retry {
			event := DownloadEventRetry{ resume: i32(value.resume) }
			handle.dlcb(handle.dlctx, value.filename.str, .retry, &event)
		}
		.completed {
			event := DownloadEventCompleted{ total: value.total, result: i32(value.result) }
			handle.dlcb(handle.dlctx, value.filename.str, .completed, &event)
		}
	}
}

fn native_fetch(context voidptr, value engine.FetchRequest) int {
	handle := unsafe { &Handle(context) }
	return int(handle.fetchcb(handle.fetchctx, value.url.str, value.directory.str, i32(value.force)))
}

fn native_ignored(context voidptr, value &engine.Package) bool {
	handle := unsafe { &Handle(context) }
	mut question := Question{ install_ignorepkg: QuestionInstallIgnorePkg{ type_: .install_ignorepkg, pkg: handle.native_package(value) } }
	handle.native_question(mut question)
	return unsafe { question.install_ignorepkg.install != 0 }
}

fn native_provider(context voidptr, dependency engine.Dependency, providers []&engine.Package) int {
	handle := unsafe { &Handle(context) }
	list := handle.native_package_list(providers)
	defer { list.free() }
	dep := dep_from_string(dependency.compute_string())
	defer { dep.free() }
	mut question := Question{ select_provider: QuestionSelectProvider{ type_: .select_provider, providers: list, depend: dep } }
	handle.native_question(mut question)
	return unsafe { int(question.select_provider.use_index) }
}

fn native_unresolvable(context voidptr, packages []&engine.Package) bool {
	handle := unsafe { &Handle(context) }
	list := handle.native_package_list(packages)
	defer { list.free() }
	mut question := Question{ remove_pkgs: QuestionRemovePkgs{ type_: .remove_pkgs, packages: list } }
	handle.native_question(mut question)
	return unsafe { question.remove_pkgs.skip != 0 }
}

fn native_conflict(context voidptr, conflict engine.PackageConflict) bool {
	handle := unsafe { &Handle(context) }
	list := handle.native_conflicts([conflict])
	if list == unsafe { nil } { return false }
	record := unsafe { &Conflict(list.data) }
	defer {
		record.free()
		list.free()
	}
	mut question := Question{ conflict: QuestionConflict{ type_: .conflict_pkg, conflict: record } }
	handle.native_question(mut question)
	return unsafe { question.conflict.remove_ != 0 }
}

fn native_replace(context voidptr, old &engine.Package, new &engine.Package, database &engine.Database) bool {
	handle := unsafe { &Handle(context) }
	mut question := Question{ replace: QuestionReplace{ type_: .replace_pkg, oldpkg: handle.native_package(old), newpkg: handle.native_package(new), newdb: handle.native_database(database) } }
	handle.native_question(mut question)
	return unsafe { question.replace.replace != 0 }
}

fn native_import(context voidptr, uid string, fingerprint string) bool {
	handle := unsafe { &Handle(context) }
	mut question := Question{ import_key: QuestionImportKey{ type_: .import_key, uid: uid.str, fingerprint: fingerprint.str } }
	handle.native_question(mut question)
	return unsafe { question.import_key.import_ != 0 }
}

fn native_corrupted(context voidptr, path string, reason engine.Errno) bool {
	handle := unsafe { &Handle(context) }
	mut question := Question{ corrupted: QuestionCorrupted{ type_: .corrupted_pkg, filepath: path.str, reason: unsafe { Errno(reason) } } }
	handle.native_question(mut question)
	return unsafe { question.corrupted.remove_ != 0 }
}

fn C.v_alpm_log_emit(CbLog, voidptr, u32, &u8)

fn native_log(context voidptr, level engine.LogLevel, message string) {
	handle := unsafe { &Handle(context) }
	C.v_alpm_log_emit(handle.logcb, handle.logctx, u32(level), message.str)
}
