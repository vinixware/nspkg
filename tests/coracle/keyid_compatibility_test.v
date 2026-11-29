module coracle

import nspkg as facade
import nspkg.engine
import os

#include "@DIR/../reference_log.h"

type KeyidLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, KeyidLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

struct KeyidTrace {
mut:
	items []string
}

fn keyid_reference_log(context voidptr, level u32, message &u8) {
	mut trace := unsafe { &KeyidTrace(context) }
	text := unsafe { cstring_to_vstring(message) }
	if level == 4 && (text.starts_with('returning error ') || text.starts_with('got error ')) {
		return
	}
	trace.items << 'log:${level}:' + text
}

fn keyid_public_log(context voidptr, level facade.LogLevel, message &u8) {
	keyid_reference_log(context, u32(level), message)
}

fn keyid_core_log(context voidptr, level engine.LogLevel, message string) {
	mut trace := unsafe { &KeyidTrace(context) }
	trace.items << 'log:${u32(level)}:' + message
}

struct KeyidFixture {
	name  string
	data  []u8
	guard bool
}

fn keyid_fixtures() []KeyidFixture {
	body := [u8(4), 0, 1, 8, 0, 0, 0, 10, 9, 16, 1, 2, 3, 4, 5, 6, 7, 8, 0, 0]
	mut fixtures := [KeyidFixture{ name: 'empty' }]
	for index, header in [[u8(0xc2), 20], [u8(0xc2), 255, 0, 0, 0, 20], [u8(0x88), 20],
		[u8(0x89), 0, 20], [u8(0x8a), 0, 0, 0, 20]] {
		mut data := header.clone()
		data << body
		fixtures << KeyidFixture{ name: 'header-${index}', data: data }
		fixtures << KeyidFixture{ name: 'multiple-${index}', data: data.repeat(2) }
	}
	mut valid := [u8(0xc2), 20]
	valid << body
	for length in 1 .. 11 {
		fixtures << KeyidFixture{ name: 'short-${length}', data: valid[..length].clone() }
	}
	for name, header in {
		'partial':            [u8(0xc2), 224]
		'indeterminate':      [u8(0x8b)]
		'wrong-new-tag':      [u8(0xc3), 20]
		'wrong-old-tag':      [u8(0x8c), 20]
		'long-declared-body': [u8(0xc2), 21]
		'invalid-header':     [u8(0x42), 20]
	} {
		mut data := header.clone()
		data << body
		fixtures << KeyidFixture{
			name:  name
			data:  data
			guard: name in [
				'wrong-new-tag',
				'wrong-old-tag',
				'long-declared-body',
			]
		}
	}
	for name, offset in {
		'version':           2
		'document-type':     3
		'hashed-overflow':   6
		'unhashed-overflow': 8
	} {
		mut data := valid.clone()
		data[offset] = 255
		fixtures << KeyidFixture{ name: name, data: data }
	}
	// both areas can carry one issuer; duplicate key IDs retain their source order.
	mut both := [u8(0xc2), 30, 4, 0, 1, 8, 0, 10]
	both << body[8..18]
	both << [u8(0), 10]
	both << body[8..]
	fixtures << KeyidFixture{ name: 'both-areas', data: both }
	fixtures << KeyidFixture{
		name: 'no-issuer'
		data: [u8(0xc2), 10, 4, 0, 1, 8, 0, 0, 0, 0, 0, 0]
	}
	for length in [192, 257, 8383] {
		mut data := if length == 257 {
			[u8(0x89), 1, 1]
		} else {
			[u8(0xc2), u8(((length - 192) >> 8) + 192), u8((length - 192) & 255)]
		}
		data << body
		data << []u8{len: length - body.len}
		fixtures << KeyidFixture{ name: 'long-packet-${length}', data: data }
	}
	for name, area in {
		'long-subpacket-header': [u8(255), 0, 0, 0, 9, 16, 1, 2, 3, 4, 5, 6, 7, 8]
		'skip-subpacket':        [u8(3), 5, 4, 4, 9, 16, 1, 2, 3, 4, 5, 6, 7, 8]
		'critical-issuer':       [u8(9), 144, 1, 2, 3, 4, 5, 6, 7, 8]
		'zero-subpacket':        [u8(0)]
	} {
		mut data := [u8(0xc2), u8(10 + area.len), 4, 0, 1, 8, 0, u8(area.len)]
		data << area
		data << [u8(0), 0, 0, 0]
		fixtures << KeyidFixture{ name: name, data: data }
	}
	mut two_byte_area := [u8(0xc2), 192, 12, 4, 0, 1, 8, 0, 0, 0, 194, 192, 0, 16, 1, 2, 3, 4,
		5, 6, 7, 8]
	two_byte_area << []u8{len: 183}
	two_byte_area << [u8(0), 0]
	fixtures << KeyidFixture{ name: 'two-byte-subpacket', data: two_byte_area }
	mut short_issuer := valid.clone()
	short_issuer[10] = 8
	fixtures << KeyidFixture{ name: 'short-issuer-length', data: short_issuer, guard: true }
	mut short_hash := valid[..valid.len - 1].clone()
	short_hash[1]--
	fixtures << KeyidFixture{ name: 'short-hash-prefix', data: short_hash, guard: true }
	mut trailing := valid.clone()
	trailing << u8(0)
	fixtures << KeyidFixture{ name: 'trailing-invalid-packet', data: trailing }
	return fixtures
}

fn keyid_reference(root string, identifier string, data []u8, prior bool) ![]string {
	handle := initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	mut trace := &KeyidTrace{}
	state := C.v_alpm_reference_log_install(handle, keyid_reference_log, trace)
	defer { C.v_alpm_reference_log_remove(handle, state) }
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
		assert int(handle.errno()) == 6
	}
	mut keys := &List(unsafe { nil })
	// keep the partial C output reachable on failure so malformed fixtures do not leak it.
	status := C.oracle_alpm_extract_keyid(handle, identifier.str, data.data, uint(data.len), &keys)
	defer {
		keys.free_inner(C.free)
		keys.free()
	}
	trace.items << if status == 0 {
		'success:${keys.strs()}'
	} else {
		'failure:${int(handle.errno())}:${handle.error().msg()}'
	}
	trace.items << 'errno:${int(handle.errno())}'
	return trace.items
}

fn keyid_public(root string, identifier string, data []u8, prior bool) ![]string {
	handle := facade.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	mut trace := &KeyidTrace{}
	handle.option_set_logcb_line(keyid_public_log, trace)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
		assert int(handle.errno()) == 6
	}
	if keys := handle.extract_keyid(identifier, data.data, uint(data.len)) {
		defer {
			keys.free_inner(C.free)
			keys.free()
		}
		trace.items << 'success:${keys.strs()}'
	} else {
		trace.items << 'failure:${err.code()}:${err.msg()}'
	}
	trace.items << 'errno:${int(handle.errno())}'
	return trace.items
}

fn keyid_core(root string, identifier string, data []u8, prior bool) ![]string {
	mut handle := engine.initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	mut trace := &KeyidTrace{}
	handle.set_log_callback(keyid_core_log, trace)!
	if prior {
		if _ := handle.register_syncdb('', 0) {
			assert false
		}
		assert int(handle.errno()) == 6
	}
	if keys := handle.extract_signature_key_ids(identifier, data) {
		trace.items << 'success:${keys}'
	} else {
		trace.items << 'failure:${err.code()}:${err.msg()}'
	}
	trace.items << 'errno:${int(handle.errno())}'
	return trace.items
}

fn test_public_keyid_logs_errno_and_owned_outputs_match_c() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-keyid-parity-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut mismatches := []string{}
	mut strict, guards := 0, 0
	for fixture in keyid_fixtures() {
		for prior in [false, true] {
			for identifier in ['fixture', 'package: name', 'line\nname', '包', 'file\x00name'] {
				expected := keyid_reference(base, identifier, fixture.data, prior)!
				for backend in ['core', 'public'] {
					actual := if backend == 'core' {
						keyid_core(base, identifier, fixture.data, prior)!
					} else {
						keyid_public(base, identifier, fixture.data, prior)!
					}
					if fixture.guard {
						guards++
						code := if prior { 6 } else { 0 }
						message := if prior {
							engine.Errno.wrong_args.strerror()
						} else {
							engine.Errno.ok.strerror()
						}
						assert expected[0].starts_with('success:'), '${fixture.name}: ${expected}'
						assert expected[1] == 'errno:${code}'
						assert actual == [
							'log:1:${identifier.all_before('\x00')}: signature format error\n',
							'failure:${code}:${message}',
							'errno:${code}',
						], '${fixture.name}: ${actual}'
					} else {
						strict++
						if actual != expected {
							mismatches << '${fixture.name}/${prior}/${identifier}/${backend}:\n${actual}\n!=\n${expected}'
						}
					}
				}
			}
		}
	}
	assert mismatches.len == 0, mismatches.join('\n')
	assert strict == 780 && guards == 100
}

fn test_keyid_pointer_length_guards_preserve_the_previous_errno() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-keyid-arguments-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	data := [u8(0xc2), 10, 4, 0, 1, 8, 0, 0, 0, 0, 0, 0]
	for prior in [false, true] {
		for index in 0 .. 4 {
			length := match index {
				0, 1 { uint(0) }
				2 { uint(1) }
				else { ~uint(0) }
			}
			pointer := if index in [0, 2] { unsafe { &u8(nil) } } else { data.data }
			mut expected := []string{}
			for backend in ['reference', 'public'] {
				mut actual := []string{}
				if backend == 'reference' {
					handle := initialize('/', base)!
					defer { handle.release() or { eprintln(err) } }
					if prior {
						if _ := handle.register_syncdb('', 0) {
							assert false
						}
					}
					if keys := handle.extract_keyid('fixture', pointer, length) {
						assert keys == unsafe { nil }
						actual << 'success'
					} else {
						actual << 'failure:${err.code()}'
					}
					actual << 'errno:${int(handle.errno())}'
				} else {
					handle := facade.initialize('/', base)!
					defer { handle.release() or { eprintln(err) } }
					if prior {
						if _ := handle.register_syncdb('', 0) {
							assert false
						}
					}
					if keys := handle.extract_keyid('fixture', pointer, length) {
						assert keys == unsafe { nil }
						actual << 'success'
					} else {
						actual << 'failure:${err.code()}'
					}
					actual << 'errno:${int(handle.errno())}'
				}
				if backend == 'reference' {
					expected = actual.clone()
				} else {
					assert actual == expected, '${index}/${prior}: ${actual} != ${expected}'
				}
			}
		}
	}
}

fn test_extracted_key_lists_own_their_strings_after_input_and_handle_release() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-keyid-ownership-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut data := [u8(0xc2), 20, 4, 0, 1, 8, 0, 0, 0, 10, 9, 16, 1, 2, 3, 4, 5, 6, 7, 8, 0, 0]
	handle := facade.initialize('/', base)!
	first := handle.extract_keyid('fixture', data.data, uint(data.len))!
	defer {
		first.free_inner(C.free)
		first.free()
	}
	second := handle.extract_keyid('fixture', data.data, uint(data.len))!
	defer {
		second.free_inner(C.free)
		second.free()
	}
	assert first != second && first.data != second.data
	handle.release()!
	for index in 0 .. data.len { data[index] = 0 }
	gc_collect()
	assert first.strs() == ['0102030405060708']
	assert second.strs() == first.strs()
	if _ := handle.extract_keyid('fixture', data.data, uint(data.len)) {
		assert false
	} else {
		assert err.code() == int(facade.Errno.handle_null)
	}
	null_handle := unsafe { &facade.Handle(nil) }
	if _ := null_handle.extract_keyid('fixture', data.data, uint(data.len)) {
		assert false
	} else {
		assert err.code() == int(facade.Errno.handle_null)
	}
}
