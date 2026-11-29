module coracle

import nspkg.engine
import nspkg.tests.archivefixtures
import nspkg.tests.httpfixtures
import nspkg.tests.retrievalfixtures
import nspkg.tests.signaturefixtures
import os

struct RetrievalTrace {
mut:
	items []string
}

struct RefreshHttpState {
mut:
	data string
	fail bool
}

fn refresh_http_reply(context voidptr, request httpfixtures.Request) httpfixtures.Response {
	state := unsafe { &RefreshHttpState(context) }
	if state.fail { return httpfixtures.Response{ status: 404, body: 'missing' } }
	if request.headers['if-modified-since'] == 'Tue, 14 Nov 2023 22:13:30 GMT' {
		return httpfixtures.Response{ status: 304 }
	}
	return httpfixtures.Response{
		body:    state.data
		headers: {
			'Last-Modified': 'Tue, 14 Nov 2023 22:13:30 GMT'
		}
	}
}

fn test_native_database_http_conditional_refresh_and_failure_cache_match_libalpm() ! {
	proxy := httpfixtures.local_only()!
	defer { proxy.restore() or { eprintln(err) } }
	dir := os.join_path(os.vtmp_dir(), 'alpm-refresh-http-parity-${os.getpid()}')
	old_base := os.join_path(dir, 'old')
	native_base := os.join_path(dir, 'native')
	old_data := archivefixtures.tar_bytes([archivefixtures.Entry{ name: 'app-1-1/desc', text: '%DESC%\nOld\n\n' }])
	new_data := archivefixtures.tar_bytes([archivefixtures.Entry{ name: 'app-1-1/desc', text: '%DESC%\nNew\n\n' }])
	for root in [old_base, native_base] {
		os.mkdir_all(os.join_path(root, 'sync'))!
		path := os.join_path(root, 'sync', 'core.db')
		os.write_file_array(path, old_data)!
		os.utime(path, 1700000000, 1700000000)!
	}
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut state := &RefreshHttpState{ data: new_data.bytestr() }
	mut server := httpfixtures.start(refresh_http_reply, state)!
	defer { server.close() or { eprintln(err) } }
	old := initialize('/', old_base)!
	defer { old.release() or { eprintln(err) } }
	mut native := engine.initialize('/', native_base)!
	defer { native.release() or { eprintln(err) } }
	old_db := old.register_syncdb('core', 0)!
	mut db := native.register_syncdb('core', 0)!
	old_db.add_server(server.url)!
	db.add_server(server.url, false)!
	assert (old_db.get_pkg('app') or { return error('missing package') }).get_desc() == 'Old'
	assert (db.get_pkg('app') or { return error('missing package') }).desc == 'Old'
	mut input := &List(unsafe { nil })
	assert (&input).append(old_db) != unsafe { nil }
	defer { input.free() }
	mut expected_trace := &RetrievalTrace{}
	mut actual_trace := &RetrievalTrace{}
	old.option_set_eventcb(reference_retrieval_event, expected_trace)!
	native.set_retrieval_callback(native_retrieval_event, actual_trace)!
	for index, force in [false, false, true] {
		expected := old.db_update(input, force)!
		actual := native.update_databases([db], force)!
		assert actual == expected
		assert actual == (index != 1)
		assert actual_trace.items == expected_trace.items
		assert (old_db.get_pkg('app') or { return error('missing package') }).get_desc() == 'New'
		assert (db.get_pkg('app') or { return error('missing package') }).desc == 'New'
		assert os.stat(db.path)!.mtime == 1700000010
	}
	state.fail = true
	mut expected_kind := 0
	old.db_update(input, false) or { expected_kind = int(old.errno()) }
	mut actual_kind := 0
	native.update_databases([db], false) or { actual_kind = int(native.errno()) }
	assert actual_kind == expected_kind
	assert actual_kind == int(engine.Errno.retrieve)
	assert actual_trace.items == expected_trace.items
	assert (old_db.get_pkg('app') or { return error('missing package') }).get_desc() == 'New'
	assert (db.get_pkg('app') or { return error('missing package') }).desc == 'New'
	assert !os.exists(native.lockfile)
	assert !os.exists(old.option_get_lockfile())
	assert !os.exists(db.path + '.part')
	assert server.snapshot().len == 8
}

fn reference_retrieval_event(context voidptr, event &Event) {
	mut trace := unsafe { &RetrievalTrace(context) }
	kind := unsafe { event.type_ }
	if kind == .database_missing {
		trace.items << 'missing:${unsafe { cstring_to_vstring(event.database_missing.dbname) }}'
	} else if kind == .pkg_retrieve_start {
		data := unsafe { event.pkg_retrieve }
		trace.items << 'packages:${data.num}:${data.total_size}'
	} else {
		trace.items << kind.str()
	}
}

fn native_retrieval_event(context voidptr, event engine.RetrievalEvent) {
	mut trace := unsafe { &RetrievalTrace(context) }
	if event.kind == .database_missing {
		trace.items << 'missing:${event.database}'
	} else if event.kind == .pkg_retrieve_start {
		trace.items << 'packages:${event.packages}:${event.total_size}'
	} else {
		trace.items << event.kind.str()
	}
}

fn reference_retrieval_fetch(context voidptr, url &u8, directory &u8, force i32) i32 {
	mut plan := unsafe { &retrievalfixtures.Plan(context) }
	text := unsafe { cstring_to_vstring(url) }
	return i32(plan.fetch(text, unsafe { cstring_to_vstring(directory) }, text.all_after_last('/'), force != 0))
}

fn native_retrieval_fetch(context voidptr, request engine.FetchRequest) int {
	mut plan := unsafe { &retrievalfixtures.Plan(context) }
	return plan.fetch(request.url, request.directory, request.filename, request.force)
}

fn retrieval_strings(values []string) &List {
	mut result := &List(unsafe { nil })
	for value in values {
		assert (&result).append_strdup(value) != unsafe { nil }
	}
	return result
}

fn test_native_cached_fetch_order_remote_siglevels_and_callbacks_match_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-fetch-parity-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut sequence := 0
	for cached in 0 .. 4 {
		for level in [0, 1, 3] {
			for cached_sigs in [false, true] {
				for remote_sigs in [false, true] {
					sequence++
					base := os.join_path(dir, sequence.str())
					old_base := os.join_path(base, 'old')
					native_base := os.join_path(base, 'native')
					for root in [old_base, native_base] {
						os.mkdir_all(os.join_path(root, 'a'))!
						os.mkdir_all(os.join_path(root, 'b'))!
						for index, name in ['one.pkg.tar', 'two.pkg.tar'] {
							if cached & (1 << index) != 0 {
								path := os.join_path(root, if index == 0 { 'a' } else { 'b' }, name)
								os.write_file(path, 'cached:${name}')!
								if cached_sigs { os.write_file(path + '.sig', 'cached signature')! }
							}
						}
					}
					old := initialize('/', old_base)!
					defer { old.release() or { eprintln(err) } }
					mut native := engine.initialize('/', native_base)!
					defer { native.release() or { eprintln(err) } }
					for name in ['a', 'b'] {
						old.option_add_cachedir(os.join_path(old_base, name))!
						native.add_string_list(.cache_dirs, os.join_path(native_base, name))!
					}
					old.option_set_remote_file_siglevel(unsafe { SigLevel(level) })!
					native.set_integer_option(.remote_file_siglevel, level)!
					mut replies := map[string]retrievalfixtures.Reply{}
					urls := ['custom://repo/one.pkg.tar', 'custom://repo/two.pkg.tar']
					for url in urls {
						replies[url] = retrievalfixtures.Reply{ status: 0, data: 'downloaded:${url}'.bytes() }
						if remote_sigs {
							replies[url + '.sig'] = retrievalfixtures.Reply{ status: 0, data: 'signature'.bytes() }
						}
					}
					mut expected_plan := &retrievalfixtures.Plan{ replies: replies.clone() }
					mut actual_plan := &retrievalfixtures.Plan{ replies: replies.clone() }
					mut expected_trace := &RetrievalTrace{}
					mut actual_trace := &RetrievalTrace{}
					old.option_set_fetchcb(reference_retrieval_fetch, expected_plan)!
					native.set_fetch_callback(native_retrieval_fetch, actual_plan)!
					old.option_set_eventcb(reference_retrieval_event, expected_trace)!
					native.set_retrieval_callback(native_retrieval_event, actual_trace)!
					input := retrieval_strings(urls)
					defer {
						input.free_inner(C.free)
						input.free()
					}
					mut expected_paths := []string{}
					mut expected_code := 0
					if files := old.fetch_pkgurl(input) {
						expected_paths = files.strs().map(it[old_base.len..])
						files.free_inner(C.free)
						files.free()
					} else {
						expected_code = int(old.errno())
					}
					mut actual_paths := []string{}
					mut actual_code := 0
					if files := native.fetch_package_urls(urls) {
						actual_paths = files.map(it[native_base.len..])
					} else {
						actual_code = int(native.errno())
					}
					assert actual_code == expected_code, sequence.str()
					assert actual_paths == expected_paths, sequence.str()
					assert actual_plan.calls == expected_plan.calls, sequence.str()
					assert actual_trace.items == expected_trace.items, sequence.str()
					for folder in ['a', 'b'] {
						old_dir := os.join_path(old_base, folder)
						native_dir := os.join_path(native_base, folder)
						assert os.ls(native_dir)!.sorted() == os.ls(old_dir)!.sorted()
						for name in os.ls(old_dir)! {
							assert os.read_bytes(os.join_path(native_dir, name))! == os.read_bytes(os.join_path(old_dir, name))!
						}
					}
				}
			}
		}
	}
	assert sequence == 48
}

struct RefreshCase {
	name              string
	level             int
	status            int
	sig_status        int
	usage             int  = 15
	servers           bool = true
	force             bool
	initial_bad       bool
	invalid_signature bool
}

fn test_native_database_refresh_callbacks_cache_and_signatures_match_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-refresh-parity-${os.getpid()}')
	home := os.join_path(dir, 'keys')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	defer { signaturefixtures.cleanup(home) or { eprintln(err) } }
	ring := signaturefixtures.create(home)!
	old_data := archivefixtures.tar_bytes([archivefixtures.Entry{ name: 'app-1-1/desc', text: '%DESC%\nOld\n\n' }])
	new_data := archivefixtures.tar_bytes([archivefixtures.Entry{ name: 'app-1-1/desc', text: '%DESC%\nNew\n\n' }])
	old_path := os.join_path(dir, 'old.db')
	new_path := os.join_path(dir, 'new.db')
	os.write_file_array(old_path, old_data)!
	os.write_file_array(new_path, new_data)!
	ring.sign(old_path, [ring.fingerprint], false)!
	ring.sign(new_path, [ring.fingerprint], false)!
	old_sig := os.read_bytes(old_path + '.sig')!
	new_sig := os.read_bytes(new_path + '.sig')!
	cases := [
		RefreshCase{ name: 'download', status: 0 },
		RefreshCase{ name: 'current', status: 1 },
		RefreshCase{ name: 'failed', status: -1 },
		RefreshCase{ name: 'forced', status: 0, force: true },
		RefreshCase{ name: 'disabled', usage: 0, servers: false },
		RefreshCase{ name: 'serverless', servers: false },
		RefreshCase{ name: 'signed', level: 1024, status: 0, sig_status: 0 },
		RefreshCase{ name: 'signed-current', level: 1024, status: 1, sig_status: 1 },
		RefreshCase{ name: 'signed-current-new-sig', level: 1024, status: 1, sig_status: 0 },
		RefreshCase{ name: 'missing-required', level: 1024, status: 0, sig_status: -1 },
		RefreshCase{ name: 'optional', level: 3072, status: 0, sig_status: -1 },
		RefreshCase{ name: 'repair', level: 1024, status: 0, sig_status: 0, initial_bad: true },
		RefreshCase{ name: 'invalid-signature', level: 1024, status: 0, sig_status: 0, invalid_signature: true },
	]
	for scenario in cases {
		base := os.join_path(dir, scenario.name)
		old_base := os.join_path(base, 'old')
		native_base := os.join_path(base, 'native')
		for root in [old_base, native_base] {
			os.mkdir_all(os.join_path(root, 'sync'))!
			os.write_file_array(os.join_path(root, 'sync', 'core.db'), old_data)!
			if scenario.level & 1024 != 0 && scenario.name != 'optional' {
				os.write_file_array(os.join_path(root, 'sync', 'core.db.sig'), if scenario.initial_bad {
					'bad'.bytes()
				} else {
					old_sig
				})!
			}
		}
		old := initialize('/', old_base)!
		defer { old.release() or { eprintln(err) } }
		old.option_set_gpgdir(home)!
		mut native := engine.initialize('/', native_base)!
		defer { native.release() or { eprintln(err) } }
		native.set_string_option(.gpgdir, home)!
		old_db := old.register_syncdb('core', scenario.level)!
		mut db := native.register_syncdb('core', u32(scenario.level))!
		old_db.set_usage(unsafe { DBUsage(scenario.usage) })!
		db.set_usage(u32(scenario.usage))!
		if scenario.servers {
			old_db.add_server('custom://first')!
			old_db.add_server('custom://second')!
			db.add_server('custom://first', false)!
			db.add_server('custom://second', false)!
		}
		old_db.get_pkgcache()
		db.package_cache() or { []&engine.Package{} }
		mut replies := map[string]retrievalfixtures.Reply{}
		replies['custom://second/core.db'] = retrievalfixtures.Reply{ status: scenario.status, data: new_data }
		replies['custom://second/core.db.sig'] = retrievalfixtures.Reply{
			status: scenario.sig_status
			data:   if scenario.invalid_signature {
				'bad'.bytes()
			} else if scenario.status == 1 {
				old_sig
			} else {
				new_sig
			}
		}
		mut expected_plan := &retrievalfixtures.Plan{ replies: replies.clone() }
		mut actual_plan := &retrievalfixtures.Plan{ replies: replies.clone() }
		mut expected_trace := &RetrievalTrace{}
		mut actual_trace := &RetrievalTrace{}
		old.option_set_fetchcb(reference_retrieval_fetch, expected_plan)!
		native.set_fetch_callback(native_retrieval_fetch, actual_plan)!
		old.option_set_eventcb(reference_retrieval_event, expected_trace)!
		native.set_retrieval_callback(native_retrieval_event, actual_trace)!
		mut input := &List(unsafe { nil })
		assert (&input).append(old_db) != unsafe { nil }
		defer { input.free() }
		mut expected_code := 0
		mut expected_updated := false
		if updated := old.db_update(input, scenario.force) {
			expected_updated = updated
		} else {
			expected_code = int(old.errno())
		}
		mut actual_code := 0
		mut actual_updated := false
		if updated := native.update_databases([db], scenario.force) {
			actual_updated = updated
		} else {
			actual_code = int(native.errno())
		}
		assert actual_code == expected_code, '${scenario.name}: ${actual_code} != ${expected_code}'
		assert actual_updated == expected_updated, scenario.name
		assert actual_plan.calls == expected_plan.calls, scenario.name
		assert actual_trace.items == expected_trace.items, scenario.name
		expected_desc := if pkg := old_db.get_pkg('app') { pkg.get_desc().clone() } else { '' }
		actual_desc := if pkg := db.get_pkg('app') { pkg.desc } else { '' }
		assert actual_desc == expected_desc, scenario.name
		assert !os.exists(native.lockfile)
		assert !os.exists(old.option_get_lockfile())
	}
}
