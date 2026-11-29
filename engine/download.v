// download state and policy follow pacman lib/libalpm/dload.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os

pub struct DownloadRequest {
pub:
	url                string
	filepath           string
	servers            []string
	cache_servers      []string
	filename           string
	force              bool
	allow_resume       bool
	optional           bool
	unlink_on_fail     bool
	download_signature bool
	signature_optional bool
	max_size           i64
	temporary          bool
	existing_mtime     i64
}

pub enum DownloadEventKind {
	init
	progress
	retry
	completed
}

pub struct DownloadEvent {
pub:
	kind       DownloadEventKind
	filename   string
	optional   bool
	resume     bool
	downloaded i64
	total      i64
	result     int
}

pub type DownloadCallback = fn (voidptr, DownloadEvent)

pub struct DownloadFile {
pub:
	path     string
	result   int
	optional bool
}

pub struct DownloadReport {
pub:
	updated bool
	files   []DownloadFile
}

#include "@DIR/native_download.h"

struct C.v_alpm_download_control {
mut:
	interrupted i32
}

fn C.v_alpm_download_stat(i32, &i64, &u32, &u64) i32
fn C.write(i32, voidptr, uint) int
fn C.ftruncate(i32, u64) i32
fn C.lseek(i32, i64, i32) i64
fn C.rename(&char, &char) i32

enum DownloadState {
	queued
	active
	done
}

struct DownloadPayload {
	request     DownloadRequest
	destination string
	partial     string
	signature   bool
mut:
	handle            &Handle
	state             DownloadState
	curl              voidptr
	attached          bool
	url               string
	fd                i32 = -1
	cache_index       int
	server_index      int
	request_errors_ok bool
	response          i64
	existing_mtime    i64
	initial_size      i64
	written           i64
	transferred       i64
	previous_progress i64  = -1
	error_buffer      []u8 = []u8{}
	failure           Errno
	detail            string
	abort_size        bool
	restarted         bool
	result            int = -1
}

pub fn (mut handle Handle) set_download_callback(callback DownloadCallback, context voidptr) ! {
	handle.check()!
	handle.download_callback = callback
	handle.download_context = context
}

pub fn (mut handle Handle) interrupt_downloads_async() int {
	if voidptr(handle) == unsafe { nil } { return -1 }
	if handle.released {
		handle.last_error = .handle_null
		handle.last_detail_valid = false
		return -1
	}
	handle.download_control.interrupted = 1
	return 0
}

fn (payload &DownloadPayload) emit(kind DownloadEventKind, downloaded i64, total i64, result int) {
	handle := payload.handle
	if voidptr(handle.download_callback) != unsafe { nil } {
		handle.download_callback(handle.download_context, DownloadEvent{
			kind:       kind
			filename:   payload.request.filename
			optional:   payload.request.optional
			resume:     payload.request.allow_resume
			downloaded: downloaded
			total:      total
			result:     result
		})
	}
}

fn (payload &DownloadPayload) emit_retry(resume bool) {
	handle := payload.handle
	if voidptr(handle.download_callback) != unsafe { nil } {
		handle.download_callback(handle.download_context, DownloadEvent{ kind: .retry, filename: payload.request.filename, resume: resume })
	}
}

fn download_host(input string) !string {
	url := c_string_prefix(input)
	if url.starts_with('file://') { return translated_message('disk') }
	start := url.index('//') or { return AlpmError{ kind: .server_bad_url } }
	mut host := url[start + 2..].all_before('/')
	if at := host.last_index('@') { host = host[at + 1..] }
	if host.len == 0 || host.len > 255 { return AlpmError{ kind: .server_bad_url } }
	return host
}

fn (mut payload DownloadPayload) next_server() bool {
	for payload.cache_index < payload.request.cache_servers.len {
		server := payload.request.cache_servers[payload.cache_index]
		payload.cache_index++
		host := download_host(server) or { '' }
		if payload.handle.server_errors[host] < 0 { continue }
		payload.url = server + '/' + payload.request.filepath
		payload.request_errors_ok = true
		return true
	}
	for payload.server_index < payload.request.servers.len {
		server := payload.request.servers[payload.server_index]
		payload.server_index++
		host := download_host(server) or { '' }
		errors := payload.handle.server_errors[host]
		if errors < 0 || errors >= 3 { continue }
		payload.url = server + '/' + payload.request.filepath
		payload.request_errors_ok = payload.request.optional
		return true
	}
	return false
}

fn (mut payload DownloadPayload) record_server_error(hard bool) {
	host := download_host(payload.url) or { return }
	mut handle := payload.handle
	if hard {
		handle.server_errors[host] = -1
	} else if !payload.request_errors_ok && handle.server_errors[host] >= 0 {
		handle.server_errors[host]++
	}
}

fn (mut payload DownloadPayload) remove_partial() {
	if C.unlink(unsafe { &char(payload.partial.str) }) != 0 && C.errno != C.ENOENT {
		payload.handle.diagnostics << 'could not remove ${payload.partial}: ${os.last_error().msg()}'
	}
}

fn (mut payload DownloadPayload) close_file() ! {
	if payload.fd >= 0 {
		fd := payload.fd
		payload.fd = -1
		if C.close(fd) != 0 { return AlpmError{ kind: .system, detail: os.last_error().msg() } }
	}
}

fn safe_download_name(name string) bool {
	return name != '' && name !in ['.', '..'] && !name.contains('/') && !name.contains('\x00')
}

fn (mut payload DownloadPayload) open_partial() ! {
	fd := C.open(unsafe { &char(payload.partial.str) }, C.O_WRONLY | C.O_CREAT | C.O_CLOEXEC | C.O_NOFOLLOW | C.O_NONBLOCK, 0o666)
	if fd < 0 { return AlpmError{ kind: .retrieve, detail: os.last_error().msg() } }
	payload.fd = fd
	mut size := i64(0)
	mut mode := u32(0)
	mut links := u64(0)
	if C.v_alpm_download_stat(fd, &size, &mode, &links) != 0 {
		return AlpmError{ kind: .system, detail: os.last_error().msg() }
	}
	// do not truncate symlinks, hard links or special files supplied as cache partials.
	if mode & 0o170000 != 0o100000 || links != 1 {
		return AlpmError{ kind: .retrieve, detail: 'partial download is not an unshared regular file' }
	}
	if payload.request.allow_resume && (payload.request.force || payload.existing_mtime == 0) {
		payload.initial_size = size
	} else {
		if C.ftruncate(fd, 0) != 0 {
			return AlpmError{ kind: .system, detail: os.last_error().msg() }
		}
	}
	if C.lseek(fd, payload.initial_size, C.SEEK_SET) < 0 {
		return AlpmError{ kind: .system, detail: os.last_error().msg() }
	}
}

fn (mut payload DownloadPayload) start(transport &DownloadTransport) ! {
	if payload.request.url != '' {
		payload.url = payload.request.url
		payload.request_errors_ok = payload.request.optional
	} else if !payload.next_server() {
		return AlpmError{ kind: .server_none }
	}
	download_host(payload.url)!
	payload.existing_mtime = payload.request.existing_mtime
	if !payload.signature {
		if info := os.stat(payload.destination) {
			if info.size != 0 { payload.existing_mtime = info.mtime }
		}
	}
	payload.open_partial()!
	transport.submit(mut payload)!
	payload.state = .active
	payload.emit(.init, 0, 0, 0)
}

fn (mut payload DownloadPayload) write_bytes(data voidptr, length uint) uint {
	if length > u64(0x7fffffffffffffff) || payload.initial_size > i64(0x7fffffffffffffff) - payload.written || i64(length) > i64(0x7fffffffffffffff) - payload.initial_size - payload.written {
		payload.abort_size = true
		return 0
	}
	if payload.request.max_size > 0 && i64(length) > payload.request.max_size - payload.initial_size - payload.written {
		payload.abort_size = true
		return 0
	}
	mut offset := uint(0)
	for offset < length {
		written := C.write(payload.fd, unsafe { &u8(data) + offset }, length - offset)
		if written < 0 && C.errno == C.EINTR { continue }
		if written <= 0 {
			payload.detail = os.last_error().msg()
			return offset
		}
		offset += uint(written)
	}
	payload.written += i64(length)
	return length
}
