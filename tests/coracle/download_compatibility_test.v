module coracle

import nspkg.engine
import nspkg.tests.httpfixtures
import os

struct TransportEvents {
mut:
	items []string
}

fn reference_transport_event(context voidptr, filename &u8, kind DownloadEventType, data voidptr) {
	mut events := unsafe { &TransportEvents(context) }
	name := unsafe { cstring_to_vstring(filename) }
	match kind {
		.init {
			value := unsafe { &DownloadEventInit(data) }
			events.items << '${name}|init|${value.optional != 0}'
		}
		.completed {
			value := unsafe { &DownloadEventCompleted(data) }
			events.items << '${name}|completed|${value.total}|${value.result}'
		}
		else {}
	}
}

fn native_transport_event(context voidptr, event engine.DownloadEvent) {
	mut events := unsafe { &TransportEvents(context) }
	match event.kind {
		.init { events.items << '${event.filename}|init|${event.optional}' }
		.completed { events.items << '${event.filename}|completed|${event.total}|${event.result}' }
		else {}
	}
}

fn transport_fixture(_ voidptr, request httpfixtures.Request) httpfixtures.Response {
	if request.path == '/redirect.pkg.tar' {
		return httpfixtures.Response{
			status:  302
			headers: {
				'Location': '/content.pkg.tar'
			}
			body:    'redirect'
		}
	}
	if request.path in ['/missing.pkg.tar', '/optional.pkg.tar.sig'] {
		return httpfixtures.Response{ status: 404, body: 'error body' }
	}
	if request.path.ends_with('.sig') { return httpfixtures.Response{ body: 'signature' } }
	if request.headers['range'] == 'bytes=4-' {
		return httpfixtures.Response{
			status:  206
			body:    'ent'
			headers: {
				'Content-Range': 'bytes 4-6/7'
			}
		}
	}
	return httpfixtures.Response{ body: 'content' }
}

fn test_native_transport_files_and_events_match_libalpm() ! {
	proxy := httpfixtures.local_only()!
	defer { proxy.restore() or { eprintln(err) } }
	dir := os.join_path(os.vtmp_dir(), 'alpm-download-parity-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut server := httpfixtures.start(transport_fixture, unsafe { nil })!
	defer { server.close() or { eprintln(err) } }
	for scenario in ['plain', 'signed', 'optional', 'redirect', 'resumed', 'missing'] {
		base := os.join_path(dir, scenario)
		old_cache := os.join_path(base, 'old')
		native_cache := os.join_path(base, 'native')
		os.mkdir_all(old_cache)!
		os.mkdir_all(native_cache)!
		old := initialize('/', base)!
		defer { old.release() or { eprintln(err) } }
		old.option_add_cachedir(old_cache)!
		mut native := engine.initialize('/', base)!
		defer { native.release() or { eprintln(err) } }
		mut expected := &TransportEvents{}
		mut actual := &TransportEvents{}
		old.option_set_dlcb(reference_transport_event, expected)!
		native.set_download_callback(native_transport_event, actual)!
		level := if scenario in ['signed', 'redirect'] {
			1
		} else if scenario == 'optional' {
			3
		} else {
			0
		}
		old.option_set_remote_file_siglevel(unsafe { SigLevel(level) })!
		name := '${scenario}.pkg.tar'
		url := server.url + '/' + name
		if scenario == 'resumed' {
			os.write_file(os.join_path(old_cache, name + '.part'), 'cont')!
			os.write_file(os.join_path(native_cache, name + '.part'), 'cont')!
		}
		mut urls := &List(unsafe { nil })
		assert (&urls).append_strdup(url) != unsafe { nil }
		defer {
			urls.free_inner(C.free)
			urls.free()
		}
		mut expected_ok := false
		if files := old.fetch_pkgurl(urls) {
			assert files.strs().map(os.base(it)) == [name]
			files.free_inner(C.free)
			files.free()
			expected_ok = true
		}
		mut actual_ok := false
		if _ := native.download_files([engine.DownloadRequest{
			url:                url
			filename:           name
			allow_resume:       true
			download_signature: level & 1 != 0
			signature_optional: level & 2 != 0
		}], native_cache) {
			actual_ok = true
		}
		assert actual_ok == expected_ok, scenario
		assert actual.items == expected.items, '${scenario}: ${actual.items} != ${expected.items}'
		mut old_files := os.ls(old_cache)!
		mut native_files := os.ls(native_cache)!
		old_files.sort()
		native_files.sort()
		assert native_files == old_files, scenario
		for filename in old_files {
			assert os.read_bytes(os.join_path(native_cache, filename))! == os.read_bytes(os.join_path(old_cache, filename))!
		}
	}
}
