// Schedule transfers and deliver callbacks on the calling thread.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os

struct ScheduledDownload {
	order   int
	payload &DownloadPayload
}

fn compare_download_order(a &ScheduledDownload, b &ScheduledDownload) int {
	if a.payload.request.max_size > b.payload.request.max_size { return -1 }
	if a.payload.request.max_size < b.payload.request.max_size { return 1 }
	return if a.order < b.order {
		-1
	} else if a.order > b.order {
		1
	} else {
		0
	}
}

pub fn (mut handle Handle) download_files(requests []DownloadRequest, directory string) !DownloadReport {
	handle.check()!
	if handle.download_active { return handle.fail(.trans_not_null, 'download is active') }
	if !os.is_dir(directory) { return handle.fail(.not_a_dir, directory) }
	handle.validate_download_requests(requests)!
	if !handle.sandbox_child && handle.uses_download_sandbox()! {
		handle.download_active = true
		handle.download_control.interrupted = 0
		defer { handle.download_active = false }
		return handle.download_sandboxed(requests, directory)
	}
	handle.download_active = true
	handle.download_control.interrupted = 0
	defer { handle.download_active = false }
	if voidptr(handle.fetch_callback) != unsafe { nil } {
		return handle.download_with_fetch_callback(requests, directory, directory)
	}
	mut all := []&DownloadPayload{}
	mut queue := []ScheduledDownload{}
	for index, request in requests {
		payload := &DownloadPayload{
			handle:      handle
			request:     DownloadRequest{ ...request, servers: request.servers.clone(), cache_servers: request.cache_servers.clone() }
			destination: os.join_path(directory, request.filename)
			partial:     os.join_path(directory, request.filename + if request.temporary {
				''
			} else {
				'.part'
			})
		}
		all << payload
		queue << ScheduledDownload{ order: index, payload: payload }
	}
	defer {
		for mut payload in all {
			$if nspkg_libcurl ? {
				payload.detach_curl()
			}
			payload.close_file() or { handle.diagnostics << 'could not close download: ${err.msg()}' }
		}
	}
	queue.sort_with_compare(compare_download_order)
	transport := handle.new_download_transport() or { return handle.fail(.libcurl, err.msg()) }
	mut active := 0
	mut next := 0
	mut failed := false
	mut failure := Errno.retrieve
	mut detail := ''
	mut updated := false
	max_streams := int(handle.opts.integers[.parallel_downloads])
	for active > 0 || (!failed && next < queue.len) {
		for !failed && active < max_streams && next < queue.len {
			mut payload := queue[next].payload
			next++
			payload.start(transport) or {
				failed = true
				failure = unsafe { Errno(err.code()) }
				detail = err.msg()
				break
			}
			active++
		}
		if active == 0 { break }
		mut payload, transfer := transport.next() or { return handle.fail(.libcurl, err.msg()) }
		completion := payload.finish(transfer, transport) or {
			failed = true
			failure = unsafe { Errno(err.code()) }
			detail = err.msg()
			$if nspkg_libcurl ? {
				payload.detach_curl()
			}
			payload.state = .done
			active--
			continue
		}
		if completion.retry { continue }
		active--
		if completion.signature != unsafe { nil } {
			mut signature := completion.signature
			all << signature
			signature.start(transport) or {
				failed = true
				failure = unsafe { Errno(err.code()) }
				detail = err.msg()
				payload.emit(.completed, 0, payload.transferred, payload.result)
				continue
			}
			active++
		}
		payload.emit(.completed, 0, payload.transferred, payload.result)
		if payload.result == -1 && !payload.request.optional {
			if !failed {
				failure = payload.failure
				detail = payload.detail
			}
			failed = true
		} else if payload.result == 0 {
			updated = true
		}
	}
	if failed { return handle.fail(failure, detail) }
	return DownloadReport{
		updated: updated
		files:   all.map(DownloadFile{ path: it.destination, result: it.result, optional: it.request.optional })
	}
}

fn (mut handle Handle) validate_download_requests(requests []DownloadRequest) ! {
	mut reserved := map[string]bool{}
	for request in requests {
		if !safe_download_name(request.filename) || request.max_size < 0 || (request.url == '') == (request.filepath == '') {
			return handle.fail(.wrong_args, 'invalid download request')
		}
		if request.url != '' && (request.servers.len != 0 || request.cache_servers.len != 0) {
			return handle.fail(.wrong_args, 'URL and mirror list are mutually exclusive')
		}
		mut names := [request.filename]
		if !request.temporary { names << request.filename + '.part' }
		if request.download_signature {
			names << [request.filename + '.sig', request.filename + '.sig.part']
		}
		for name in names {
			if reserved[name] {
				return handle.fail(.wrong_args, 'overlapping download destinations')
			}
			reserved[name] = true
		}
	}
}
