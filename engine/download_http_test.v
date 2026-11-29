module engine

import nspkg.tests.httpfixtures
import os

fn download_http_fixture(_ voidptr, request httpfixtures.Request) httpfixtures.Response {
	return match request.path {
		'/redirect' {
			httpfixtures.Response{
				status:  302
				headers: {
					'Location': '/app.pkg.tar'
				}
				body:    'redirect body'
			}
		}
		'/app.pkg.tar' {
			if request.headers['range'] == 'bytes=4-' {
				httpfixtures.Response{
					status:  206
					body:    'ent'
					headers: {
						'Content-Range': 'bytes 4-6/7'
					}
				}
			} else if 'if-modified-since' in request.headers {
				httpfixtures.Response{ status: 304 }
			} else {
				httpfixtures.Response{
					body:    'content'
					headers: {
						'Last-Modified': 'Tue, 14 Nov 2023 22:13:20 GMT'
					}
				}
			}
		}
		'/app.pkg.tar.sig' { httpfixtures.Response{ body: 'signature' } }
		'/wrong-range' {
			if 'range' in request.headers {
				httpfixtures.Response{ status: 206, body: 'bad', headers: {
					'Content-Range': 'bytes 0-2/3'
				} }
			} else {
				httpfixtures.Response{ body: 'restarted' }
			}
		}
		'/no-range' { httpfixtures.Response{ body: 'content' } }
		'/error/app.pkg.tar' {
			httpfixtures.Response{ status: 404, body: 'error page must never reach the package' }
		}
		'/truncated/app.pkg.tar' { httpfixtures.Response{ body: 'cont', length: 7 } }
		'/unknown-size' { httpfixtures.Response{ body: 'x'.repeat(32768), chunked: true } }
		'/slow-a', '/slow-b' { httpfixtures.Response{ body: 'parallel', delay_ms: 100 } }
		else { httpfixtures.Response{ status: 404, body: 'missing' } }
	}
}

fn test_http_redirect_signatures_resume_retry_and_unknown_length_limit() ! {
	proxy := httpfixtures.local_only()!
	defer { proxy.restore() or { eprintln(err) } }
	dir := os.join_path(os.vtmp_dir(), 'native-download-http-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut server := httpfixtures.start(download_http_fixture, unsafe { nil })!
	defer { server.close() or { eprintln(err) } }
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	redirect := DownloadRequest{ url: server.url + '/redirect', filename: 'app.pkg.tar', download_signature: true }
	assert handle.download_files([redirect], dir)!.updated
	assert os.read_file(os.join_path(dir, 'app.pkg.tar'))! == 'content'
	assert os.read_file(os.join_path(dir, 'app.pkg.tar.sig'))! == 'signature'
	assert server.snapshot().map(it.path) == ['/redirect', '/app.pkg.tar', '/app.pkg.tar.sig']
	assert os.stat(os.join_path(dir, 'app.pkg.tar'))!.mtime == 1700000000
	current := handle.download_files([DownloadRequest{ url: server.url + '/app.pkg.tar', filename: 'app.pkg.tar' }], dir)!
	assert !current.updated
	assert current.files[0].result == 1
	assert server.snapshot().last().headers['if-modified-since'] == 'Tue, 14 Nov 2023 22:13:20 GMT'
	os.write_file(os.join_path(dir, 'resumed.part'), 'cont')!
	assert handle.download_files([DownloadRequest{ url: server.url + '/app.pkg.tar', filename: 'resumed', allow_resume: true }], dir)!.updated
	assert os.read_file(os.join_path(dir, 'resumed'))! == 'content'
	assert server.snapshot().last().headers['range'] == 'bytes=4-'
	assert handle.download_files([DownloadRequest{
		filename:     'retry'
		filepath:     'app.pkg.tar'
		servers:      [
			server.url + '/error',
			server.url,
		]
		allow_resume: true
	}], dir)!.updated
	assert os.read_file(os.join_path(dir, 'retry'))! == 'content'
	assert handle.download_files([DownloadRequest{
		filename:     'truncated'
		filepath:     'app.pkg.tar'
		servers:      [
			server.url + '/truncated',
			server.url,
		]
		allow_resume: true
	}], dir)!.updated
	assert os.read_file(os.join_path(dir, 'truncated'))! == 'content'
	if _ := handle.download_files([DownloadRequest{ url: server.url + '/unknown-size', filename: 'limited', max_size: 1024 }], dir) {
		assert false
	}
	assert handle.errno() == .libcurl
	assert !os.exists(os.join_path(dir, 'limited'))
	assert !os.exists(os.join_path(dir, 'limited.part'))
	os.write_file(os.join_path(dir, 'no-range.part'), 'cont')!
	assert handle.download_files([DownloadRequest{ url: server.url + '/no-range', filename: 'no-range', allow_resume: true }], dir)!.updated
	assert os.read_file(os.join_path(dir, 'no-range'))! == 'content'
	requests := server.snapshot()
	assert requests[requests.len - 2].headers['range'] == 'bytes=4-'
	assert 'range' !in requests.last().headers
	assert handle.server_errors[download_host(server.url)!] == 3
	if _ := handle.download_files([DownloadRequest{ filepath: 'app.pkg.tar', filename: 'blocked', servers: [server.url] }], dir) {
		assert false
	}
	assert handle.errno() == .server_none
	assert handle.download_files([DownloadRequest{ filepath: 'app.pkg.tar', filename: 'cache-server', cache_servers: [server.url] }], dir)!.updated
}

fn test_oversized_optional_download_does_not_interrupt_other_transfers() ! {
	proxy := httpfixtures.local_only()!
	defer { proxy.restore() or { eprintln(err) } }
	dir := os.join_path(os.vtmp_dir(), 'native-download-optional-limit-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut server := httpfixtures.start(download_http_fixture, unsafe { nil })!
	defer { server.close() or { eprintln(err) } }
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	handle.set_integer_option(.parallel_downloads, 2)!
	report := handle.download_files([
		DownloadRequest{ url: server.url + '/unknown-size', filename: 'optional', optional: true, max_size: 1024 },
		DownloadRequest{ url: server.url + '/slow-a', filename: 'required' },
	], dir)!
	assert report.updated
	assert report.files.map(it.result) == [-1, 0]
	assert !os.exists(os.join_path(dir, 'optional.part'))
	assert os.read_file(os.join_path(dir, 'required'))! == 'parallel'
}

fn test_http_parallelism_respects_configured_streams() ! {
	proxy := httpfixtures.local_only()!
	defer { proxy.restore() or { eprintln(err) } }
	dir := os.join_path(os.vtmp_dir(), 'native-download-parallel-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	for streams in [1, 2] {
		mut server := httpfixtures.start(download_http_fixture, unsafe { nil })!
		mut handle := initialize('/', dir)!
		handle.set_integer_option(.parallel_downloads, streams)!
		requests := ['a', 'b'].map(DownloadRequest{ url: server.url + '/slow-' + it, filename: 'parallel-${streams}-' + it })
		assert handle.download_files(requests, dir)!.updated
		assert server.peak() == streams
		handle.release()!
		server.close()!
	}
}

fn test_net_downloader_streams_chunked_data_and_validates_resumed_offset() ! {
	$if nspkg_libcurl ? {
		return
	}
	proxy := httpfixtures.local_only()!
	defer { proxy.restore() or { eprintln(err) } }
	dir := os.join_path(os.vtmp_dir(), 'alpm-net-stream-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut server := httpfixtures.start(download_http_fixture, unsafe { nil })!
	defer { server.close() or { eprintln(err) } }
	mut handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	os.write_file(os.join_path(dir, 'resumed.part'), 'cont')!
	report := handle.download_files([
		DownloadRequest{ url: server.url + '/wrong-range', filename: 'resumed', allow_resume: true },
		DownloadRequest{ url: server.url + '/unknown-size', filename: 'chunked' },
	], dir)!
	assert report.files.map(it.result) == [0, 0]
	assert os.read_file(os.join_path(dir, 'resumed'))! == 'restarted'
	assert os.read_file(os.join_path(dir, 'chunked'))! == 'x'.repeat(32768)
	requests := server.snapshot()
	assert requests[0].headers['range'] == 'bytes=4-'
	assert requests[1].path == '/wrong-range' && 'range' !in requests[1].headers
}
