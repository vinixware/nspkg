module main

import nspkg.tests.coracle as reference
import nspkg as facade
import nspkg.engine
import json2
import os

#include "@DIR/reference_log.h"

type ImportLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, ImportLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

struct Question {
mut:
	seen      []string
	accept    bool
	actions   []string
	recording bool
}

struct Observation {
	success   bool
	known     bool
	questions []string
	detail    string
	code      int
	actions   []string
}

fn (mut question Question) record(level u32, message string) {
	if !question.recording { return }
	if message.starts_with('looking up key ') || message.starts_with('key lookup ')
		|| message.starts_with('key ') || message.starts_with('gpg error: ')
		|| message.starts_with('importing key') || message.starts_with('could not import key') {
		question.actions << 'log:${level}:' + message
	}
}

fn import_reference_log(context voidptr, level u32, message &u8) {
	mut question := unsafe { &Question(context) }
	question.record(level, unsafe { cstring_to_vstring(message) })
}

fn import_core_log(context voidptr, level engine.LogLevel, message string) {
	mut question := unsafe { &Question(context) }
	question.record(u32(level), message)
}

fn import_public_log(context voidptr, level facade.LogLevel, message &u8) {
	import_reference_log(context, u32(level), message)
}

fn public_answer(context voidptr, value &facade.Question) {
	reference_answer(context, unsafe { &reference.Question(value) })
}

fn answer(context voidptr, uid string, fingerprint string) bool {
	mut question := unsafe { &Question(context) }
	question.seen << '${uid}|${fingerprint}'
	question.recording = true
	question.actions << 'question:${uid}|${fingerprint}'
	return question.accept
}

fn reference_answer(context voidptr, value &reference.Question) {
	if unsafe { value.type_ } != .import_key { return }
	mut question := unsafe { &reference.QuestionImportKey(value) }
	uid := if question.uid == unsafe { nil } {
		''
	} else {
		unsafe { cstring_to_vstring(question.uid) }
	}
	fingerprint := unsafe { cstring_to_vstring(question.fingerprint) }
	question.import_ = i32(answer(context, uid, fingerprint))
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	if os.args.len != 8 {
		return error('expected home, fingerprint, uid, accept, database path, backend and action')
	}
	home := os.args[1]
	fingerprint := os.args[2]
	uid := os.args[3]
	mut handle := engine.initialize('/', os.args[5])!
	defer { handle.release() or { eprintln(err) } }
	handle.set_string_option(.gpgdir, home)!
	mut question := &Question{ accept: os.args[4] == 'yes' }
	handle.set_signature_questions(engine.SignatureQuestions{ context: question, import_key: answer })!
	handle.set_log_callback(import_core_log, question)!
	mut detail := ''
	mut code := 0
	mut success := false
	if os.args[6] == 'reference' {
		old := reference.initialize('/', os.args[5])!
		defer { old.release() or { eprintln(err) } }
		old.option_set_gpgdir(home)!
		old.option_set_questioncb(reference_answer, question)!
		state := C.v_alpm_reference_log_install(old, import_reference_log, question)
		defer { C.v_alpm_reference_log_remove(old, state) }
		if os.args[7].starts_with('db:') {
			db := old.register_syncdb(os.args[7].all_after('db:'), 1024)!
			success = db.get_valid() or {
				detail = err.msg()
				false
			}
			code = int(old.errno())
		} else if pkg := old.pkg_load(os.args[7], 1, 9) {
			success = true
			pkg.free_pkg()!
		} else {
			detail = err.msg()
			code = int(old.errno())
		}
		code = int(old.errno())
	} else if os.args[6] == 'public' {
		public := facade.initialize('/', os.args[5])!
		defer { public.release() or { eprintln(err) } }
		public.option_set_gpgdir(home)!
		public.option_set_questioncb(public_answer, question)!
		public.option_set_logcb_line(import_public_log, question)!
		if os.args[7].starts_with('db:') {
			db := public.register_syncdb(os.args[7].all_after('db:'), 1024)!
			success = db.get_valid() or {
				detail = err.msg()
				false
			}
			code = int(public.errno())
		} else if pkg := public.pkg_load(os.args[7], 1, 9) {
			success = true
			pkg.free_pkg()!
		} else {
			detail = err.msg()
			code = int(public.errno())
		}
		code = int(public.errno())
	} else if os.args[7] == 'import' {
		success = handle.import_key(uid, fingerprint) or {
			detail = err.msg()
			code = int(handle.errno())
			false
		}
	} else if os.args[7].starts_with('db:') {
		mut db := handle.register_syncdb(os.args[7].all_after('db:'), 1024)!
		success = db.get_valid() or {
			detail = err.msg()
			false
		}
		code = int(handle.errno())
	} else {
		if _ := handle.load_package(os.args[7], true, 9) {
			success = true
		} else {
			detail = err.msg()
			code = int(handle.errno())
		}
	}
	if os.args[6] !in ['reference', 'public'] { code = int(handle.errno()) }
	question.recording = false
	known := handle.key_in_keychain(fingerprint)!
	println(json2.encode(Observation{ success: success, known: known, questions: question.seen, detail: detail, code: code, actions: question.actions }))
}
