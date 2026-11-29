// curl ABI access only; transfer scheduling and filesystem decisions stay in V.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os
import sync

#flag -lcurl
#include "@DIR/native_curl.h"

struct C.CURLMsg {
	msg         i32
	easy_handle voidptr
}

fn C.curl_global_init(int) i32
fn C.curl_easy_init() voidptr
fn C.curl_easy_cleanup(voidptr)
fn C.curl_easy_strerror(i32) &char
fn C.curl_multi_init() voidptr
fn C.curl_multi_cleanup(voidptr) i32
fn C.curl_multi_add_handle(voidptr, voidptr) i32
fn C.curl_multi_remove_handle(voidptr, voidptr) i32
fn C.curl_multi_perform(voidptr, &i32) i32
fn C.curl_multi_poll(voidptr, voidptr, u32, i32, &i32) i32
fn C.curl_multi_info_read(voidptr, &i32) &C.CURLMsg
fn C.curl_multi_strerror(i32) &char
fn C.v_alpm_curl_long(voidptr, i32, i64) i32
fn C.v_alpm_curl_offset(voidptr, i32, i64) i32
fn C.v_alpm_curl_pointer(voidptr, i32, voidptr) i32
fn C.v_alpm_curl_write(voidptr, fn (voidptr, uint, uint, voidptr) uint) i32
fn C.v_alpm_curl_header(voidptr, fn (voidptr, uint, uint, voidptr) uint) i32
fn C.v_alpm_curl_progress(voidptr, fn (voidptr, i64, i64, i64, i64) i32) i32
fn C.v_alpm_curl_info_long(voidptr, i32, &i64) i32
fn C.v_alpm_curl_info_offset(voidptr, i32, &i64) i32
fn C.v_alpm_curl_info_string(voidptr, i32, &&char) i32
fn C.v_alpm_curl_message_result(&C.CURLMsg) i32
fn C.v_alpm_curl_payload(voidptr, &voidptr) i32

struct CurlRuntime {
mut:
	mutex &sync.Mutex = sync.new_mutex()
	ready bool
}

const curl_runtime = &CurlRuntime{}

fn curl_multi_error(status i32) string {
	return unsafe { cstring_to_vstring(C.curl_multi_strerror(status)) }
}

fn check_curl(status i32) ! {
	if status != 0 {
		return AlpmError{ kind: .libcurl, detail: unsafe { cstring_to_vstring(C.curl_easy_strerror(status)) } }
	}
}

fn check_curl_multi(status i32) ! {
	if status != 0 { return AlpmError{ kind: .libcurl, detail: curl_multi_error(status) } }
}

fn (mut handle Handle) initialize_downloads() ! {
	if handle.curl_multi != unsafe { nil } { return }
	mut runtime := curl_runtime
	runtime.mutex.@lock()
	defer { runtime.mutex.unlock() }
	if !runtime.ready {
		check_curl(C.curl_global_init(C.CURL_GLOBAL_DEFAULT))!
		runtime.ready = true
	}
	if handle.curl_multi == unsafe { nil } {
		handle.curl_multi = C.curl_multi_init()
		if handle.curl_multi == unsafe { nil } {
			return AlpmError{ kind: .libcurl, detail: 'cannot initialize curl multi handle' }
		}
	}
}

fn download_header_callback(_ voidptr, size uint, count uint, context voidptr) uint {
	if count != 0 && size > ~uint(0) / count { return 0 }
	mut payload := unsafe { &DownloadPayload(context) }
	if C.v_alpm_curl_info_long(payload.curl, C.CURLINFO_RESPONSE_CODE, &payload.response) != 0 {
		return 0
	}
	return size * count
}

fn download_write_callback(data voidptr, size uint, count uint, context voidptr) uint {
	if count != 0 && size > ~uint(0) / count { return 0 }
	length := size * count
	mut payload := unsafe { &DownloadPayload(context) }
	if payload.handle.download_control.interrupted != 0 { return 0 }
	if payload.response >= 300 { return length }
	return payload.write_bytes(data, length)
}

fn download_progress_callback(context voidptr, total i64, downloaded i64, _ i64, _ i64) i32 {
	mut payload := unsafe { &DownloadPayload(context) }
	if payload.handle.download_control.interrupted != 0 { return 1 }
	if payload.response >= 300 || downloaded < 0 || total <= 0 || downloaded > total { return 0 }
	if payload.previous_progress == downloaded { return 0 }
	payload.emit(.progress, downloaded, total, 0)
	payload.previous_progress = downloaded
	return 0
}

fn (mut payload DownloadPayload) configure_curl() ! {
	curl := payload.curl
	for status in [
		C.v_alpm_curl_pointer(curl, C.CURLOPT_URL, payload.url.str),
		C.v_alpm_curl_pointer(curl, C.CURLOPT_ERRORBUFFER, payload.error_buffer.data),
		C.v_alpm_curl_pointer(curl, C.CURLOPT_WRITEDATA, payload),
		C.v_alpm_curl_pointer(curl, C.CURLOPT_HEADERDATA, payload),
		C.v_alpm_curl_pointer(curl, C.CURLOPT_XFERINFODATA, payload),
		C.v_alpm_curl_pointer(curl, C.CURLOPT_PRIVATE, payload),
		C.v_alpm_curl_write(curl, download_write_callback),
		C.v_alpm_curl_header(curl, download_header_callback),
		C.v_alpm_curl_progress(curl, download_progress_callback),
		C.v_alpm_curl_long(curl, C.CURLOPT_CONNECTTIMEOUT, 10),
		C.v_alpm_curl_long(curl, C.CURLOPT_MAXREDIRS, 10),
		C.v_alpm_curl_long(curl, C.CURLOPT_FILETIME, 1),
		C.v_alpm_curl_long(curl, C.CURLOPT_NOPROGRESS, 0),
		C.v_alpm_curl_long(curl, C.CURLOPT_FOLLOWLOCATION, 1),
		C.v_alpm_curl_long(curl, C.CURLOPT_NOSIGNAL, 1),
		C.v_alpm_curl_long(curl, C.CURLOPT_NETRC, C.CURL_NETRC_OPTIONAL),
		C.v_alpm_curl_long(curl, C.CURLOPT_TCP_KEEPALIVE, 1),
		C.v_alpm_curl_long(curl, C.CURLOPT_TCP_KEEPIDLE, 60),
		C.v_alpm_curl_long(curl, C.CURLOPT_TCP_KEEPINTVL, 60),
		C.v_alpm_curl_long(curl, C.CURLOPT_HTTPAUTH, i64(C.CURLAUTH_ANY)),
	] {
		check_curl(status)!
	}
	if payload.handle.opts.integers[.disable_download_timeout] == 0 {
		check_curl(C.v_alpm_curl_long(curl, C.CURLOPT_LOW_SPEED_LIMIT, 1))!
		check_curl(C.v_alpm_curl_long(curl, C.CURLOPT_LOW_SPEED_TIME, 10))!
	}
	if payload.request.max_size > 0 {
		check_curl(C.v_alpm_curl_offset(curl, C.CURLOPT_MAXFILESIZE_LARGE, payload.request.max_size))!
	}
	if useragent := os.getenv_opt('HTTP_USER_AGENT') {
		check_curl(C.v_alpm_curl_pointer(curl, C.CURLOPT_USERAGENT, useragent.str))!
	}
	if payload.initial_size > 0 {
		check_curl(C.v_alpm_curl_offset(curl, C.CURLOPT_RESUME_FROM_LARGE, payload.initial_size))!
	} else if !payload.request.force && payload.existing_mtime != 0 {
		check_curl(C.v_alpm_curl_long(curl, C.CURLOPT_TIMECONDITION, C.CURL_TIMECOND_IFMODSINCE))!
		check_curl(C.v_alpm_curl_offset(curl, C.CURLOPT_TIMEVALUE_LARGE, payload.existing_mtime))!
	}
}

fn (mut payload DownloadPayload) detach_curl() {
	if payload.curl == unsafe { nil } { return }
	// ftp teardown can still touch progress/error pointers after a transfer finishes.
	for status in [
		C.v_alpm_curl_long(payload.curl, C.CURLOPT_NOPROGRESS, 1),
		C.v_alpm_curl_pointer(payload.curl, C.CURLOPT_ERRORBUFFER, unsafe { nil }),
	] {
		check_curl(status) or { payload.handle.diagnostics << err.msg() }
	}
	if payload.attached {
		status := C.curl_multi_remove_handle(payload.handle.curl_multi, payload.curl)
		if status != 0 { payload.handle.diagnostics << curl_multi_error(status) }
		payload.attached = false
	}
	C.curl_easy_cleanup(payload.curl)
	payload.curl = unsafe { nil }
}

struct DownloadTransport {
	multi voidptr
}

fn (mut handle Handle) new_download_transport() !&DownloadTransport {
	handle.initialize_downloads()!
	return &DownloadTransport{ multi: handle.curl_multi }
}

fn (transport &DownloadTransport) submit(mut payload DownloadPayload) ! {
	payload.curl = C.curl_easy_init()
	if payload.curl == unsafe { nil } {
		return AlpmError{ kind: .libcurl, detail: 'cannot initialize curl easy handle' }
	}
	payload.error_buffer = []u8{len: int(C.CURL_ERROR_SIZE)}
	payload.configure_curl()!
	check_curl_multi(C.curl_multi_add_handle(transport.multi, payload.curl))!
	payload.attached = true
}

fn (transport &DownloadTransport) next() !(&DownloadPayload, TransferResult) {
	for {
		mut running := i32(0)
		check_curl_multi(C.curl_multi_perform(transport.multi, &running))!
		for {
			mut messages := i32(0)
			message := C.curl_multi_info_read(transport.multi, &messages)
			if message == unsafe { nil } { break }
			if message.msg != C.CURLMSG_DONE { continue }
			mut pointer := voidptr(unsafe { nil })
			check_curl(C.v_alpm_curl_payload(message.easy_handle, &pointer))!
			if pointer == unsafe { nil } { return error('download payload missing') }
			mut payload := unsafe { &DownloadPayload(pointer) }
			result := payload.curl_result(C.v_alpm_curl_message_result(message))!
			return payload, result
		}
		check_curl_multi(C.curl_multi_poll(transport.multi, unsafe { nil }, 0, 1000, unsafe { nil }))!
	}
	return error('no active download')
}

fn (mut payload DownloadPayload) curl_result(code i32) !TransferResult {
	mut bytes := i64(0)
	mut remaining := i64(-1)
	mut remote_time := i64(-1)
	mut condition := i64(0)
	mut effective := &char(unsafe { nil })
	for result in [
		C.v_alpm_curl_info_long(payload.curl, C.CURLINFO_RESPONSE_CODE, &payload.response),
		C.v_alpm_curl_info_offset(payload.curl, C.CURLINFO_SIZE_DOWNLOAD_T, &bytes),
		C.v_alpm_curl_info_offset(payload.curl, C.CURLINFO_CONTENT_LENGTH_DOWNLOAD_T, &remaining),
		C.v_alpm_curl_info_offset(payload.curl, C.CURLINFO_FILETIME_T, &remote_time),
		C.v_alpm_curl_info_long(payload.curl, C.CURLINFO_CONDITION_UNMET, &condition),
		C.v_alpm_curl_info_string(payload.curl, C.CURLINFO_EFFECTIVE_URL, &effective),
	] {
		check_curl(result)!
	}

	return TransferResult{
		status:        match code {
			0 { TransferStatus.ok }
			C.CURLE_RANGE_ERROR, C.CURLE_BAD_DOWNLOAD_RESUME { .range_error }
			C.CURLE_COULDNT_RESOLVE_HOST { .resolve_error }
			C.CURLE_FILESIZE_EXCEEDED { .too_large }
			else { .failed }
		}
		bytes:         bytes
		expected:      remaining
		remote_time:   remote_time
		unmodified:    condition == 1
		effective_url: gpg_string(effective)
		detail:        if payload.error_buffer[0] != 0 {
			c_string_prefix(payload.error_buffer.bytestr())
		} else {
			unsafe { cstring_to_vstring(C.curl_easy_strerror(code)) }
		}
	}
}
