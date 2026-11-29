module main

import nspkg as facade
import nspkg.engine
import nspkg.tests.coracle as reference
import encoding.base64
import json2
import os

#include "@DIR/reference_log.h"
#include <sys/resource.h>
#include <dlfcn.h>
#flag linux -ldl
#flag linux -Wl,--export-dynamic-symbol=gpgme_new
#flag linux -Wl,--export-dynamic-symbol=gpgme_data_new_from_fd
#flag linux -Wl,--export-dynamic-symbol=gpgme_data_new_from_stream
#flag linux -Wl,--export-dynamic-symbol=gpgme_data_new_from_mem
#flag linux -Wl,--export-dynamic-symbol=gpgme_data_release

struct C.rlimit {
mut:
	rlim_cur u64
	rlim_max u64
}

fn C.getrlimit(i32, &C.rlimit) i32
fn C.setrlimit(i32, &C.rlimit) i32
fn C.dlsym(voidptr, &char) voidptr
fn C.gpgme_data_new_from_mem(data &&C.gpgme_data, const_buffer &char, size uint, copy i32) u32

type NewSignatureContext = fn (&&C.gpgme_context) u32
type NewSignatureFdData = fn (&&C.gpgme_data, i32) u32
type NewSignatureStreamData = fn (&&C.gpgme_data, &C.FILE) u32
type NewSignatureMemoryData = fn (data &&C.gpgme_data, const_buffer &char, size uint, copy i32) u32
type ReleaseSignatureData = fn (&C.gpgme_data)

struct DataFault {
mut:
	ordinal  int
	calls    int
	depth    int
	watch    bool
	previous &C.gpgme_data = unsafe { nil }
	releases int
	trace    &Trace = unsafe { nil }
}

const data_fault = &DataFault{}

fn (mut state DataFault) begin() (bool, bool) {
	outer := state.depth == 0
	if outer && state.ordinal > 0 {
		state.calls++
		if state.calls == state.ordinal {
			state.ordinal = 0
			state.trace.items << 'data-fail'
			return outer, true
		}
	}
	state.depth++
	return outer, false
}

fn (mut state DataFault) created(outer bool, status u32, data &&C.gpgme_data) {
	if outer && state.watch && status == 0 && state.previous == unsafe { nil } {
		state.previous = unsafe { *data }
	}
}

@[export: 'gpgme_data_new_from_fd']
fn signature_fault_fd_data(data &&C.gpgme_data, descriptor i32) u32 {
	symbol := C.dlsym(unsafe { voidptr(C.RTLD_NEXT) }, c'gpgme_data_new_from_fd')
	if symbol == unsafe { nil } { return u32(C.GPG_ERR_GENERAL) }
	real_new := unsafe { NewSignatureFdData(symbol) }
	mut state := unsafe { data_fault }
	mut outer, fail := false, false
	if state != unsafe { nil } { outer, fail = state.begin() }
	if fail { return u32(C.GPG_ERR_ENOMEM) }
	defer { if state != unsafe { nil } { state.depth-- } }
	status := real_new(data, descriptor)
	if state != unsafe { nil } { state.created(outer, status, data) }
	return status
}

@[export: 'gpgme_data_new_from_stream']
fn signature_fault_stream_data(data &&C.gpgme_data, stream &C.FILE) u32 {
	symbol := C.dlsym(unsafe { voidptr(C.RTLD_NEXT) }, c'gpgme_data_new_from_stream')
	if symbol == unsafe { nil } { return u32(C.GPG_ERR_GENERAL) }
	real_new := unsafe { NewSignatureStreamData(symbol) }
	mut state := unsafe { data_fault }
	mut outer, fail := false, false
	if state != unsafe { nil } { outer, fail = state.begin() }
	if fail { return u32(C.GPG_ERR_ENOMEM) }
	defer { if state != unsafe { nil } { state.depth-- } }
	status := real_new(data, stream)
	if state != unsafe { nil } { state.created(outer, status, data) }
	return status
}

@[export: 'gpgme_data_release']
fn signature_fault_release_data(data &C.gpgme_data) {
	mut state := unsafe { data_fault }
	if state != unsafe { nil } && state.watch && data != unsafe { nil } && data == state.previous {
		state.releases++
	}
	symbol := C.dlsym(unsafe { voidptr(C.RTLD_NEXT) }, c'gpgme_data_release')
	assert symbol != unsafe { nil }
	real_release := unsafe { ReleaseSignatureData(symbol) }
	real_release(data)
}

@[export: 'gpgme_data_new_from_mem']
fn signature_fault_memory_data(data &&C.gpgme_data, buffer &char, size uint, copy i32) u32 {
	symbol := C.dlsym(unsafe { voidptr(C.RTLD_NEXT) }, c'gpgme_data_new_from_mem')
	if symbol == unsafe { nil } { return u32(C.GPG_ERR_GENERAL) }
	real_new := unsafe { NewSignatureMemoryData(symbol) }
	mut state := unsafe { data_fault }
	mut outer, fail := false, false
	if state != unsafe { nil } { outer, fail = state.begin() }
	if fail { return u32(C.GPG_ERR_ENOMEM) }
	defer { if state != unsafe { nil } { state.depth-- } }
	status := real_new(data, buffer, size, copy)
	if state != unsafe { nil } { state.created(outer, status, data) }
	return status
}

struct ContextFault {
mut:
	remaining int
	trace     &Trace = unsafe { nil }
}

const context_fault = &ContextFault{}

@[export: 'gpgme_new']
fn signature_fault_new(context &&C.gpgme_context) u32 {
	mut state := unsafe { context_fault }
	if state != unsafe { nil } && state.remaining > 0 {
		state.remaining--
		state.trace.items << 'new-fail'
		return u32(C.GPG_ERR_ENOMEM)
	}
	symbol := C.dlsym(unsafe { voidptr(C.RTLD_NEXT) }, c'gpgme_new')
	if symbol == unsafe { nil } { return u32(C.GPG_ERR_GENERAL) }
	real_new := unsafe { NewSignatureContext(symbol) }
	return real_new(context)
}

type InitLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, InitLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

struct Trace {
	root string
mut:
	items           []string
	reenter         bool
	reenter_on      string
	nested_core     &engine.Handle  = unsafe { nil }
	nested_public   &facade.Package = unsafe { nil }
	fault_on        string
	fault_applied   bool
	saved_limit     C.rlimit
	signatures_only bool
	data_ordinal    int
}

fn (mut trace Trace) finish_attempt() {
	mut state := unsafe { data_fault }
	if state != unsafe { nil } && state.watch {
		state.watch = false
		state.previous = unsafe { nil }
		trace.items << 'data-releases:${state.releases}'
	}
	if trace.fault_applied {
		assert C.setrlimit(C.RLIMIT_NOFILE, &trace.saved_limit) == 0
		trace.fault_applied = false
		trace.items << 'restore'
	}
}

fn (mut trace Trace) log(level u32, message string) {
	if level == 4 && (message.starts_with('returning error ') || message.starts_with('got error ')) {
		return
	}
	if trace.signatures_only && level == 4 {
		prefixes := ['GPGME ', 'checking signature for ', 'looking up key ', 'key ', 'key:',
			'gpg error:', 'sig data:', 'sig path ', 'signature ', 'missing required signature',
			'missing optional signature', 'fingerprint:', 'summary:', 'status:', 'timestamp:',
			'exp_timestamp:', 'validity:']
		if !prefixes.any(message.starts_with(it)) { return }
	}
	trace.items << 'log:${level}:' + message.replace(trace.root, 'ROOT')
	if trace.data_ordinal > 0 && message.starts_with('checking signature for ') {
		mut state := unsafe { data_fault }
		state.ordinal = trace.data_ordinal
		state.trace = trace
		state.watch = true
		trace.data_ordinal = 0
	}
	if trace.fault_on != '' && message.starts_with(trace.fault_on) {
		trace.fault_on = ''
		assert C.getrlimit(C.RLIMIT_NOFILE, &trace.saved_limit) == 0
		limited := C.rlimit{ rlim_cur: 0, rlim_max: trace.saved_limit.rlim_max }
		assert C.setrlimit(C.RLIMIT_NOFILE, &limited) == 0
		trace.fault_applied = true
		trace.items << 'limit:0'
	}
	if trace.reenter && message.starts_with(trace.reenter_on) {
		trace.reenter = false
		path := os.join_path(trace.root, 'package.pkg.tar')
		if trace.nested_core != unsafe { nil } {
			if results := trace.nested_core.check_signature(path, none) {
				if results.len == 1 && results[0].status == .valid && results[0].key.known {
					trace.items << 'reentry:${int(trace.nested_core.errno())}:${results.len}'
				} else {
					trace.items << 'reentry-invalid'
				}
			} else {
				trace.items << 'reentry-error:${err}'
			}
		} else {
			if results := trace.nested_public.check_pgp_signature() {
				if results.count == 1 && unsafe { results.results[0].status == .valid && results.results[0].key.data != nil } {
					trace.items << 'reentry:0:${results.count}'
				} else {
					trace.items << 'reentry-invalid'
				}
				results.cleanup() or { trace.items << 'cleanup-error:${err}' }
			} else {
				trace.items << 'reentry-error'
			}
		}
	}
}

fn reference_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &Trace(context) }
	trace.log(level, unsafe { cstring_to_vstring(message) })
}

fn public_log(context voidptr, level facade.LogLevel, message &u8) {
	mut trace := unsafe { &Trace(context) }
	trace.log(u32(level), unsafe { cstring_to_vstring(message) })
}

fn core_log(context voidptr, level engine.LogLevel, message string) {
	mut trace := unsafe { &Trace(context) }
	trace.log(u32(level), message)
}

fn reference_results(list &reference.SigList) []string {
	mut out := []string{}
	for i in 0 .. int(list.count) {
		value := unsafe { list.results[i] }
		out << '${int(value.status)}:${int(value.validity)}:${value.key.data != unsafe { nil }}:' + unsafe { cstring_to_vstring(value.key.fingerprint) }
	}
	return out
}

fn run_load_probe(backend string, root string, home string, path string, trace &Trace) ! {
	mut events := unsafe { trace }
	if backend == 'reference' {
		handle := reference.initialize('/', root)!
		defer { handle.release() or { eprintln(err) } }
		handle.option_set_gpgdir(home)!
		state := C.v_alpm_reference_log_install(handle, reference_log, events)
		defer { C.v_alpm_reference_log_remove(handle, state) }
		for attempt in 0 .. 2 {
			events.items << 'call:${attempt}'
			if pkg := handle.pkg_load(path, 1, 9) {
				code := int(handle.errno())
				events.items << 'loaded:${pkg.get_name()}:${pkg.get_version()}:${code}'
				pkg.free_pkg()!
			} else {
				events.items << 'error:${int(handle.errno())}'
			}
			events.finish_attempt()
		}
	} else if backend == 'public' {
		handle := facade.initialize('/', root)!
		defer { handle.release() or { eprintln(err) } }
		handle.option_set_gpgdir(home)!
		handle.option_set_logcb_line(public_log, events)!
		defer { handle.option_set_logcb_line(unsafe { nil }, unsafe { nil }) or { eprintln(err) } }
		for attempt in 0 .. 2 {
			events.items << 'call:${attempt}'
			if pkg := handle.pkg_load(path, 1, 9) {
				code := int(handle.errno())
				events.items << 'loaded:${pkg.get_name()}:${pkg.get_version()}:${code}'
				pkg.free_pkg()!
			} else {
				events.items << 'error:${int(handle.errno())}'
			}
			events.finish_attempt()
		}
	} else {
		mut handle := engine.initialize('/', root)!
		defer { handle.release() or { eprintln(err) } }
		handle.set_string_option(.gpgdir, home)!
		handle.set_log_callback(core_log, events)!
		defer { handle.set_log_callback(unsafe { nil }, unsafe { nil }) or { eprintln(err) } }
		for attempt in 0 .. 2 {
			events.items << 'call:${attempt}'
			if pkg := handle.load_package(path, true, 9) {
				events.items << 'loaded:${pkg.name}:${pkg.version}:${int(handle.errno())}'
			} else {
				events.items << 'error:${int(handle.errno())}'
			}
			events.finish_attempt()
		}
	}
}

fn run() ! {
	if os.args.len != 5 {
		return error('expected backend, root, keyring and configured/default mode')
	}
	backend, root, home := os.args[1], os.args[2], os.args[3]
	mode := os.args[4]
	path := os.join_path(root, 'package.pkg.tar')
	mut embedded := ?string(none)
	if mode.contains('embedded') {
		embedded = base64.encode(os.read_bytes(path + '.sig')!)
	}
	mut trace := &Trace{ root: root }
	trace.data_ordinal = match mode {
		'fault-data-first', 'fault-data-embedded-first' { 1 }
		'fault-data-second', 'fault-data-embedded-second' { 2 }
		else { 0 }
	}
	trace.signatures_only = mode.starts_with('load-')
	if mode.ends_with('-new') {
		mut state := unsafe { context_fault }
		state.remaining = 1
		state.trace = trace
	}
	defer { trace.finish_attempt() }
	trace.fault_on = match mode {
		'fault-version', 'load-version' { 'GPGME version:' }
		'fault-info', 'load-info' { 'GPGME engine info:' }
		'fault-check', 'load-check' { 'checking signature for ' }
		else { '' }
	}
	trace.reenter_on = if mode == 'reenter-info' { 'GPGME engine info:' } else { 'GPGME version:' }
	os.chdir(root)!
	os.setenv('GNUPGHOME', home, true)
	if mode.starts_with('load-') {
		run_load_probe(backend, root, home, path, trace)!
		println(json2.encode(trace.items))
		return
	}
	if backend == 'reference' {
		handle := reference.initialize('/', root)!
		defer { handle.release() or { eprintln(err) } }
		if mode != 'default' { handle.option_set_gpgdir(home)! }
		mut pkg := &reference.Package(unsafe { nil })
		if embedded != none {
			db := handle.register_syncdb('core', 0)!
			found := db.get_pkg('app') or { return error('missing ${backend} embedded signature package') }
			pkg = found
		} else {
			pkg = handle.pkg_load(path, 0, 0)!
		}
		defer { if embedded == none { pkg.free_pkg() or { eprintln(err) } } }
		state := C.v_alpm_reference_log_install(handle, reference_log, trace)
		defer { C.v_alpm_reference_log_remove(handle, state) }
		for attempt in 0 .. 2 {
			trace.items << 'call:${attempt}'
			if result := pkg.check_pgp_signature() {
				code := int(handle.errno())
				trace.items << 'result:${code}:${reference_results(result)}'
				result.cleanup()!
			} else {
				trace.items << 'error:${int(handle.errno())}'
			}
			trace.finish_attempt()
		}
	} else if backend == 'public' {
		handle := facade.initialize('/', root)!
		defer { handle.release() or { eprintln(err) } }
		if mode != 'default' { handle.option_set_gpgdir(home)! }
		mut pkg := &facade.Package(unsafe { nil })
		if embedded != none {
			db := handle.register_syncdb('core', 0)!
			found := db.get_pkg('app') or { return error('missing ${backend} embedded signature package') }
			pkg = found
		} else {
			pkg = handle.pkg_load(path, 0, 0)!
		}
		defer { if embedded == none { pkg.free_pkg() or { eprintln(err) } } }
		nested := facade.initialize('/', root)!
		defer { nested.release() or { eprintln(err) } }
		nested.option_set_gpgdir(home)!
		nested_pkg := nested.pkg_load(path, 0, 0)!
		defer { nested_pkg.free_pkg() or { eprintln(err) } }
		if mode.starts_with('reenter') {
			trace.nested_public = nested_pkg
			trace.reenter = true
			nested.option_set_logcb_line(public_log, trace)!
		}
		defer { nested.option_set_logcb_line(unsafe { nil }, unsafe { nil }) or { eprintln(err) } }
		handle.option_set_logcb_line(public_log, trace)!
		// the reference logger is detached before package and handle cleanup.
		defer { handle.option_set_logcb_line(unsafe { nil }, unsafe { nil }) or { eprintln(err) } }
		for attempt in 0 .. if mode == 'switch' { 6 } else { 2 } {
			if mode == 'switch' && attempt in [2, 4] {
				handle.option_set_gpgdir(if attempt == 2 { home + '-other' } else { home })!
			}
			trace.items << 'call:${attempt}'
			if result := pkg.check_pgp_signature() {
				code := int(handle.errno())
				trace.items << 'result:${code}:${reference_results(unsafe { &reference.SigList(result) })}'
				result.cleanup()!
			} else {
				trace.items << 'error:${int(handle.errno())}'
			}
			trace.finish_attempt()
		}
	} else {
		mut handle := engine.initialize('/', root)!
		defer { handle.release() or { eprintln(err) } }
		if mode != 'default' { handle.set_string_option(.gpgdir, home)! }
		mut nested := engine.initialize('/', root)!
		defer { nested.release() or { eprintln(err) } }
		if mode.starts_with('reenter') {
			nested.set_string_option(.gpgdir, home)!
			nested.set_log_callback(core_log, trace)!
			trace.nested_core = nested
			trace.reenter = true
		}
		defer { nested.set_log_callback(unsafe { nil }, unsafe { nil }) or { eprintln(err) } }
		handle.set_log_callback(core_log, trace)!
		defer { handle.set_log_callback(unsafe { nil }, unsafe { nil }) or { eprintln(err) } }
		for attempt in 0 .. if mode == 'switch' { 6 } else { 2 } {
			if mode == 'switch' && attempt in [2, 4] {
				handle.set_string_option(.gpgdir, if attempt == 2 { home + '-other' } else { home })!
			}
			trace.items << 'call:${attempt}'
			if result := handle.check_signature(if embedded != none {
				'package.pkg.tar'
			} else {
				path
			}, embedded) {
				code := int(handle.errno())
				values := result.map('${int(it.status)}:${int(it.validity)}:${it.key.known}:${it.key.fingerprint}')
				trace.items << 'result:${code}:${values}'
			} else {
				trace.items << 'error:${int(handle.errno())}'
			}
			trace.finish_attempt()
		}
	}
	println(json2.encode(trace.items))
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
