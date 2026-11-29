module engine

import nspkg.tests.retrievalfixtures
import os

struct FetchEvents {
mut:
	items []RetrievalEvent
}

fn fetch_event(context voidptr, event RetrievalEvent) {
	mut state := unsafe { &FetchEvents(context) }
	state.items << event
}

fn planned_fetch(context voidptr, request FetchRequest) int {
	mut plan := unsafe { &retrievalfixtures.Plan(context) }
	return plan.fetch(request.url, request.directory, request.filename, request.force)
}

fn incorrect_fetch(context voidptr, request FetchRequest) int {
	mode := unsafe { *(&int(context)) }
	if mode == 2 { return 2 }
	if mode == 1 {
		os.mkdir(request.directory + request.filename) or {
			eprintln(err)
			return -1
		}
	}
	return 0
}

fn test_fetch_callback_cannot_report_success_without_a_regular_output_file() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-fetch-invalid-callback-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	handle.add_string_list(.cache_dirs, dir)!
	for mode in 0 .. 3 {
		handle.set_fetch_callback(incorrect_fetch, &mode)!
		if _ := handle.fetch_package_urls(['custom://host/claimed-${mode}.pkg.tar']) {
			assert false
		}
		assert handle.errno() == .retrieve
		assert handle.error().msg().contains(['did not supply', 'non-regular', 'invalid status'][mode])
	}
}

fn test_cache_selection_fetch_order_signatures_and_temporary_names() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-package-fetch-${os.getpid()}')
	source := os.join_path(dir, 'source')
	readonly_cache := os.join_path(dir, 'readonly')
	cache := os.join_path(dir, 'new', 'cache')
	os.mkdir_all(source)!
	os.mkdir_all(readonly_cache)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	defer { os.chmod(readonly_cache, 0o755) or { eprintln(err) } }
	os.write_file(os.join_path(source, 'new.pkg.tar'), 'new')!
	os.write_file(os.join_path(source, 'new.pkg.tar.sig'), 'signature')!
	os.write_file(os.join_path(source, 'payload'), 'generic')!
	os.write_file(os.join_path(readonly_cache, 'cached.pkg.tar'), 'cached')!
	os.chmod(readonly_cache, 0o555)!
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	handle.set_string_list(.cache_dirs, [readonly_cache, cache])!
	mut events := &FetchEvents{}
	handle.set_retrieval_callback(fetch_event, events)!
	old_mask := C.umask(0o077)
	defer { C.umask(old_mask) }
	assert handle.cache_directory()! == cache + '/'
	assert os.stat(cache)!.mode & 0o777 == 0o755
	url := 'file://' + os.join_path(source, 'new.pkg.tar')
	paths := handle.fetch_package_urls([url, 'file:///missing/cached.pkg.tar'])!
	assert paths == [os.join_path(readonly_cache, 'cached.pkg.tar'),
		os.join_path(cache, 'new.pkg.tar')]
	assert events.items.map(it.kind) == [RetrievalEventKind.pkg_retrieve_start, .pkg_retrieve_done]
	assert events.items[0].packages == 1
	assert os.read_file(paths[1])! == 'new'
	temporary := handle.fetch_package_urls(['file://' + os.join_path(source, 'payload')])![0]
	assert os.base(temporary).starts_with('alpmtmp.')
	assert os.read_file(temporary)! == 'generic'
	assert os.stat(temporary)!.mode & 0o777 == 0o600
	handle.set_integer_option(.default_siglevel, 3)!
	handle.set_integer_option(.remote_file_siglevel, i64(sig_use_default))!
	assert handle.fetch_package_urls([url])! == [os.join_path(cache, 'new.pkg.tar')]
	assert os.read_file(os.join_path(cache, 'new.pkg.tar.sig'))! == 'signature'
	events.items.clear()
	assert handle.fetch_package_urls(['file:///missing/new.pkg.tar'])! == [os.join_path(cache, 'new.pkg.tar')]
	assert events.items.len == 0
	os.rm(os.join_path(source, 'new.pkg.tar.sig'))!
	os.rm(os.join_path(cache, 'new.pkg.tar.sig'))!
	assert handle.fetch_package_urls([url])!.len == 1
	assert events.items.map(it.kind) == [RetrievalEventKind.pkg_retrieve_start, .pkg_retrieve_done]
	before := os.ls(cache)!.sorted()
	if _ := handle.fetch_package_urls(['file://' + os.join_path(source, 'payload'), 'invalid-url']) {
		assert false
	}
	assert handle.errno() == .retrieve
	assert os.ls(cache)!.sorted() == before
}

fn test_cache_tmpdir_fallback_and_external_fetch_destination_contract() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-fetch-callback-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	saved := os.getenv_opt('TMPDIR')
	assert os.setenv('TMPDIR', dir, true) == 0
	defer {
		if value := saved {
			assert os.setenv('TMPDIR', value, true) == 0
		} else {
			assert os.unsetenv('TMPDIR') == 0
		}
	}
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	assert handle.cache_directory()! == dir + '/'
	assert handle.string_list(.cache_dirs)! == [dir + '/']
	mut plan := &retrievalfixtures.Plan{
		replies: {
			'custom://host/download': retrievalfixtures.Reply{ status: 0, data: 'body'.bytes() }
		}
	}
	handle.set_fetch_callback(planned_fetch, plan)!
	path := handle.fetch_package_urls(['custom://host/download'])![0]
	assert os.read_file(path)! == 'body'
	assert os.base(path).starts_with('alpmtmp.')
	assert plan.calls[0].filename == os.base(path)
	assert plan.calls[0].trailing_slash
	assert handle.curl_multi == unsafe { nil }
	plan.replies['custom://host/app.pkg.tar'] = retrievalfixtures.Reply{ status: 0, data: 'app'.bytes() }
	paths := handle.fetch_package_urls(['custom://host/app.pkg.tar', 'custom://host/app.pkg.tar'])!
	assert paths.len == 2
	assert paths[0] == paths[1]
	assert plan.calls.len == 2
	if _ := handle.fetch_package_urls(['custom://one/conflict.pkg.tar', 'custom://two/conflict.pkg.tar']) {
		assert false
	}
	assert handle.errno() == .wrong_args
}
