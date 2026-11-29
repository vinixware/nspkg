// completion, retry and companion-signature policy follow pacman dload.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os

struct DownloadFinish {
	retry     bool
	signature &DownloadPayload = unsafe { nil }
}

fn (mut payload DownloadPayload) retry(transport &DownloadTransport) !bool {
	if !payload.next_server() { return false }
	payload.restarted = false
	payload.retry_transfer(payload.request.allow_resume, transport)!
	return true
}

fn (mut payload DownloadPayload) retry_transfer(resume bool, transport &DownloadTransport) ! {
	$if nspkg_libcurl ? {
		payload.detach_curl()
	}
	mut size := i64(0)
	mut mode := u32(0)
	mut links := u64(0)
	if C.v_alpm_download_stat(payload.fd, &size, &mode, &links) != 0 {
		return AlpmError{ kind: .system, detail: os.last_error().msg() }
	}
	payload.initial_size = if resume { size } else { 0 }
	if !resume && C.ftruncate(payload.fd, 0) != 0 {
		return AlpmError{ kind: .system, detail: os.last_error().msg() }
	}
	if C.lseek(payload.fd, payload.initial_size, C.SEEK_SET) < 0 {
		return AlpmError{ kind: .system, detail: os.last_error().msg() }
	}
	payload.written = 0
	payload.response = 0
	payload.previous_progress = -1
	payload.detail = ''
	transport.submit(mut payload)!
	payload.emit_retry(resume)
}

fn (payload &DownloadPayload) companion(effective_url string) &DownloadPayload {
	effective_name := effective_url.all_after_last('/').all_before('?')
	url := if effective_name.contains(payload.handle.opts.strings[.db_extension]) || effective_name.contains('.pkg') {
		effective_url
	} else {
		payload.url
	}
	return &DownloadPayload{
		handle:      payload.handle
		signature:   true
		destination: payload.destination + '.sig'
		partial:     payload.destination + '.sig.part'
		request:     DownloadRequest{
			url:            url + '.sig'
			filename:       payload.request.filename + '.sig'
			force:          payload.request.force
			optional:       payload.request.signature_optional
			unlink_on_fail: payload.request.unlink_on_fail
			max_size:       16384
		}
	}
}

enum TransferStatus {
	ok
	failed
	range_error
	resolve_error
	too_large
}

struct TransferResult {
	status        TransferStatus
	bytes         i64
	expected      i64 = -1
	remote_time   i64 = -1
	unmodified    bool
	effective_url string
	detail        string
}

fn (mut payload DownloadPayload) finish(transfer TransferResult, transport &DownloadTransport) !DownloadFinish {
	// retry unsupported or exhausted ranges once, without trusting a complete-size partial.
	if payload.initial_size > 0 && !payload.restarted && payload.handle.download_control.interrupted == 0 && (transfer.status == .range_error || payload.response == 416 || (transfer.status == .ok && transfer.bytes == 0 && transfer.expected == payload.initial_size)) {
		payload.restarted = true
		payload.existing_mtime = 0
		payload.retry_transfer(false, transport)!
		return DownloadFinish{ retry: true }
	}
	mut companion := &DownloadPayload(unsafe { nil })
	mut remove_on_failure := payload.request.unlink_on_fail
	if transfer.status == .ok && payload.response < 400 {
		payload.transferred = transfer.bytes
		if !payload.signature && payload.request.download_signature {
			companion = payload.companion(transfer.effective_url)
		}
		if transfer.unmodified && transfer.bytes == 0 {
			payload.result = 1
		} else if transfer.expected != -1 && transfer.bytes != -1 && transfer.expected != transfer.bytes {
			payload.failure = .retrieve
			payload.detail = 'truncated download: ${transfer.bytes}/${transfer.expected}'
		} else {
			payload.result = 0
		}
	} else {
		payload.failure = if transfer.status == .ok {
			Errno.retrieve
		} else if transfer.status == .resolve_error {
			Errno.server_bad_url
		} else {
			Errno.libcurl
		}
		payload.detail = if transfer.status == .ok {
			'The requested URL returned error: ${payload.response}'
		} else if payload.detail != '' {
			payload.detail
		} else {
			transfer.detail
		}
		if payload.handle.download_control.interrupted == 0 {
			host := download_host(payload.url) or { payload.url }
			reason := if payload.abort_size {
				'expected download size exceeded'
			} else {
				payload.detail
			}
			severity := if payload.request_errors_ok && transfer.status != .resolve_error {
				LogLevel.debug
			} else {
				LogLevel.error
			}
			payload.handle.log(severity, localized_message("failed retrieving file '%s' from %s : %s\n", payload.request.filename, host, reason))
		}
		if payload.abort_size {
			payload.detail = 'expected download size exceeded'
			remove_on_failure = true
			payload.record_server_error(false)
		} else if payload.handle.download_control.interrupted != 0 {
			payload.failure = .trans_abort
			payload.detail = 'download interrupted'
		} else {
			payload.record_server_error(transfer.status == .resolve_error)
			if payload.retry(transport)! { return DownloadFinish{ retry: true } }
			if transfer.status == .ok || transfer.status == .too_large || payload.initial_size + payload.written == 0 {
				remove_on_failure = true
			}
		}
	}
	$if nspkg_libcurl ? {
		payload.detach_curl()
	}
	payload.close_file()!
	if transfer.remote_time >= 0 {
		os.utime(payload.partial, transfer.remote_time, transfer.remote_time) or { payload.handle.diagnostics << 'could not set download timestamp: ${err.msg()}' }
	}
	if payload.result == 0 {
		if C.rename(unsafe { &char(payload.partial.str) }, unsafe { &char(payload.destination.str) }) != 0 {
			payload.result = -1
			payload.failure = .retrieve
			payload.detail = 'could not rename download: ${os.last_error().msg()}'
		}
	}
	if payload.result == 1 || (payload.result == -1 && remove_on_failure) {
		payload.remove_partial()
	}
	payload.state = .done
	return DownloadFinish{ signature: companion }
}
