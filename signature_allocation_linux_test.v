module nspkg

import nspkg.engine
import nspkg.tests.archivefixtures
import nspkg.tests.signaturefixtures
import os

#flag -Wl,--wrap=calloc
#flag -Wl,--wrap=strdup
#flag -Wl,--wrap=gpgme_key_unref

@[c_extern]
fn C.__real_calloc(uint, uint) voidptr

@[c_extern]
fn C.__real_strdup(&u8) &u8

@[c_extern]
fn C.__real_gpgme_key_unref(voidptr)

struct SignatureFaultState {
mut:
	watch        bool
	fail_array   bool
	fail_string  int
	string_calls int
	failures     int
	key          voidptr
	releases     int
}

const signature_fault_state = &SignatureFaultState{}

@[export: '__wrap_calloc']
fn signature_fault_calloc(count uint, size uint) voidptr {
	mut state := unsafe { signature_fault_state }
	if state != unsafe { nil } && state.watch && state.fail_array && size == sizeof(SigResult) && count == 3 {
		state.fail_array = false
		state.failures++
		C.errno = C.ENOMEM
		return unsafe { nil }
	}
	return C.__real_calloc(count, size)
}

@[export: '__wrap_strdup']
fn signature_fault_strdup(value &u8) &u8 {
	mut state := unsafe { signature_fault_state }
	if state != unsafe { nil } && state.watch && state.fail_string > 0 {
		state.string_calls++
		if state.string_calls == state.fail_string {
			state.failures++
			C.errno = C.ENOMEM
			return unsafe { nil }
		}
	}
	return C.__real_strdup(value)
}

@[export: '__wrap_gpgme_key_unref']
fn signature_fault_unref(key voidptr) {
	mut state := unsafe { signature_fault_state }
	if state != unsafe { nil } && state.watch && state.key == key { state.releases++ }
	C.__real_gpgme_key_unref(key)
}

fn test_signature_conversion_allocation_failures_release_owned_keys() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-signature-allocation-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	ring := signaturefixtures.create(os.join_path(base, 'keys'))!
	defer { signaturefixtures.cleanup(ring.path) or { eprintln(err) } }
	path := os.join_path(base, 'package.pkg.tar')
	archivefixtures.write(path, [archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = app\npkgver = 1-1\n' }], false)!
	ring.sign(path, [ring.fingerprint], false)!
	handle := initialize('/', base)!
	defer { handle.release() or { eprintln(err) } }
	handle.option_set_gpgdir(ring.path)!
	for failure in 0 .. 3 {
		mut core := handle.native_handle()!
		original := core.check_signature_owned(path, none)!
		assert original.results.len == 1
		key := original.key_data[0]
		assert key != unsafe { nil }
		// the public conversion takes the original reference; this extra one proves liveness.
		C.gpgme_key_ref(unsafe { &C._gpgme_key(key) })
		defer { engine.release_signature_key(key) }
		verification := engine.SignatureVerification{
			results:  [original.results[0],
				engine.SigResult{ key: engine.PGPKey{ fingerprint: 'A'.repeat(40) } },
				engine.SigResult{ key: engine.PGPKey{ fingerprint: 'B'.repeat(40) } }]
			key_data: [key, unsafe { nil }, unsafe { nil }]
		}
		mut state := unsafe { signature_fault_state }
		state.watch = true
		state.fail_array = failure == 0
		state.fail_string = failure
		state.string_calls = 0
		state.failures = 0
		state.key = key
		state.releases = 0
		defer { state.watch = false }
		mut accepted := false
		if list := handle.native_siglist(verification) {
			accepted = true
			list.cleanup()!
		}
		state.watch = false
		assert !accepted
		assert state.failures == 1
		assert state.releases == 1
		assert handle.errno() == .memory
		view := engine.signature_key_view(key)
		assert unsafe { cstring_to_vstring(view.fingerprint) } == ring.fingerprint
	}
}
