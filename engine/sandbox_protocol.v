// worker frames are bounded and checked against parent-owned request identities.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import json2
import os

const sandbox_frame_limit = 65536

enum SandboxMessageKind {
	download
	diagnostic
	log
	result
}

struct SandboxMessage {
	kind    SandboxMessageKind
	event   DownloadEvent
	updated bool
	message string
	level   LogLevel
}

struct SandboxWriter {
	fd     i32
	handle &Handle
mut:
	failed bool
}

fn (mut writer SandboxWriter) send(message SandboxMessage) ! {
	if writer.failed { return error('sandbox pipe is closed') }
	frame := json2.encode(message) + '\n'
	if frame.len > sandbox_frame_limit {
		writer.failed = true
		return error('oversized sandbox message')
	}
	mut offset := 0
	for offset < frame.len {
		written := C.write(writer.fd, unsafe { frame.str + offset }, uint(frame.len - offset))
		if written < 0 && C.errno == C.EINTR { continue }
		if written <= 0 {
			writer.failed = true
			return os.last_error()
		}
		offset += int(written)
	}
}

fn (mut writer SandboxWriter) send_failure(message string) {
	writer.send(SandboxMessage{ kind: .result, message: message.limit(4096) }) or { writer.failed = true }
}

fn (mut writer SandboxWriter) send_diagnostics(messages []string) {
	for message in messages {
		writer.send(SandboxMessage{ kind: .diagnostic, message: message.limit(4096) }) or {
			writer.failed = true
			return
		}
	}
}

fn sandbox_download_callback(context voidptr, event DownloadEvent) {
	mut writer := unsafe { &SandboxWriter(context) }
	writer.send(SandboxMessage{ kind: .download, event: event }) or {
		writer.failed = true
		writer.handle.interrupt_downloads_async()
	}
}

struct SandboxFileState {
	optional  bool
	signature bool
mut:
	started   bool
	completed bool
	result    int = -1
}

struct SandboxProtocol {
	requests []DownloadRequest
mut:
	files       map[string]SandboxFileState
	signatures  []string
	finished    bool
	updated     bool
	failure     string
	diagnostics int
}

fn new_sandbox_protocol(requests []DownloadRequest) SandboxProtocol {
	mut files := map[string]SandboxFileState{}
	for request in requests {
		files[request.filename] = SandboxFileState{ optional: request.optional }
		if request.download_signature {
			files[request.filename + '.sig'] = SandboxFileState{ optional: request.signature_optional, signature: true }
		}
	}
	return SandboxProtocol{ requests: requests, files: files }
}

fn (mut state SandboxProtocol) accept(mut handle Handle, frame string) ! {
	if state.finished { return error('sandbox message after final result') }
	message := json2.decode[SandboxMessage](frame)!
	match message.kind {
		.diagnostic {
			state.diagnostics++
			if state.diagnostics > 64 + state.files.len * 16 || message.message.len > 4096 {
				return error('too many sandbox diagnostics')
			}
			handle.diagnostics << message.message
		}
		.log {
			state.diagnostics++
			if state.diagnostics > 64 + state.files.len * 16 || message.message.len > 4096 {
				return error('too many sandbox diagnostics')
			}
			if message.level !in [.error, .warning, .debug, .function] {
				return error('invalid sandbox log level')
			}
			handle.log(message.level, message.message)
		}
		.result {
			if message.message.len > 4096 { return error('oversized sandbox result') }
			state.finished = true
			state.updated = message.updated
			state.failure = message.message
		}
		.download {
			event := message.event
			if event.filename !in state.files { return error('unknown sandbox download filename') }
			mut file := state.files[event.filename]
			if file.completed || (event.kind != .init && !file.started) {
				return error('out-of-order sandbox download event')
			}
			if event.downloaded < 0 || event.total < 0 {
				return error('negative sandbox transfer size')
			}
			match event.kind {
				.init {
					if file.started { return error('duplicate sandbox download initialization') }
					file.started = true
					if file.signature {
						state.signatures << event.filename
					}
				}
				.completed {
					if event.result !in [-1, 0, 1] {
						return error('invalid sandbox download result')
					}
					file.completed = true
					file.result = event.result
				}
				else {}
			}
			state.files[event.filename] = file
			if voidptr(handle.download_callback) != unsafe { nil } {
				handle.download_callback(handle.download_context, DownloadEvent{ ...event, optional: file.optional })
			}
		}
	}
}

fn (state &SandboxProtocol) report(directory string) !DownloadReport {
	mut names := state.requests.map(it.filename)
	names << state.signatures
	mut files := []DownloadFile{}
	mut updated := false
	for name in names {
		file := state.files[name]
		if state.finished && state.failure == '' && (!file.completed || (!file.optional && file.result == -1)) {
			return error('incomplete sandbox download result')
		}
		if file.result == 0 { updated = true }
		files << DownloadFile{ path: os.join_path(directory, name), result: file.result, optional: file.optional }
	}
	for request in state.requests {
		if state.finished && state.failure == '' && request.download_signature && state.files[request.filename].result != -1 && !state.files[request.filename + '.sig'].completed {
			return error('missing sandbox signature result')
		}
	}
	if state.finished && state.failure == '' && updated != state.updated {
		return error('inconsistent sandbox download result')
	}
	return DownloadReport{ updated: updated, files: files }
}

fn sandbox_log_callback(context voidptr, level LogLevel, message string) {
	mut writer := unsafe { &SandboxWriter(context) }
	writer.send(SandboxMessage{ kind: .log, level: level, message: message.limit(4096) }) or {
		writer.failed = true
		writer.handle.interrupt_downloads_async()
	}
}
