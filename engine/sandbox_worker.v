// typed signal records keep libc ABI details out of the worker lifecycle.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os
import time

@[typedef]
struct C.v_alpm_saved_signal {}

@[typedef]
struct C.v_alpm_saved_mask {}

fn C.v_alpm_signal_ignore(i32, &C.v_alpm_saved_signal) i32
fn C.v_alpm_signal_restore(i32, &C.v_alpm_saved_signal) i32
fn C.v_alpm_signal_default(i32) i32
fn C.v_alpm_signal_block(i32, &C.v_alpm_saved_mask) i32
fn C.v_alpm_mask_restore(&C.v_alpm_saved_mask) i32
fn C.v_alpm_pipe_ready(i32, i32) i32
fn C.v_alpm_wait_child(i32, &i32, i32) i32
fn C.v_alpm_exit_status(i32) i32
fn C.v_alpm_term_signal(i32) i32
fn C.v_alpm_close_range(u32, u32) i32
fn C.v_alpm_duplicate_pipe(i32) i32
fn C.v_alpm_callback_pipe(&i32) i32

fn sandbox_close_descriptors(keep i32) ! {
	ranges := [u32(3), u32(keep - 1), u32(keep + 1), ~u32(0)]
	for index := 0; index < ranges.len; index += 2 {
		first := ranges[index]
		last := ranges[index + 1]
		if first > last { continue }
		if C.v_alpm_close_range(first, last) != 0 {
			if C.errno != C.ENOSYS { return os.last_error() }
			limit := C.sysconf(C._SC_OPEN_MAX)
			if limit < 0 { return os.last_error() }
			for fd := first; fd < u32(limit) && fd <= last; fd++ {
				if C.close(i32(fd)) != 0 && C.errno != C.EBADF { return os.last_error() }
			}
		}
	}
	nullfd := C.open(c'/dev/null', C.O_RDWR | C.O_CLOEXEC)
	if nullfd < 0 { return os.last_error() }
	mut failure := ''
	for fd := i32(0); fd < 3; fd++ {
		if C.dup2(nullfd, fd) < 0 {
			failure = os.last_error().msg()
			break
		}
	}
	if nullfd > 2 && C.close(nullfd) != 0 && failure == '' { failure = os.last_error().msg() }
	if failure != '' { return error(failure) }
}

fn (mut handle Handle) sandbox_worker_child(stage &SandboxStage, pipefd i32, mask &C.v_alpm_saved_mask) {
	writer := C.v_alpm_duplicate_pipe(pipefd)
	if writer < 0 { C._exit(2) }
	mut context := &SandboxWriter{ fd: writer, handle: handle }
	if C.v_alpm_mask_restore(mask) != 0 { C._exit(2) }
	for number in [C.SIGINT, C.SIGQUIT, C.SIGCHLD] {
		if C.v_alpm_signal_default(number) != 0 { C._exit(2) }
	}
	sandbox_close_descriptors(writer) or {
		context.send_failure(err.msg())
		C._exit(2)
	}
	$if nspkg_libcurl ? {
		// inherited curl connections refer to descriptors just closed; use a fresh multi.
		handle.curl_multi = C.curl_multi_init()
		if handle.curl_multi == unsafe { nil } {
			context.send_failure('cannot initialize child curl handle')
			C._exit(2)
		}
	}
	handle.download_active = false
	handle.sandbox_child = true
	handle.fetch_callback = unsafe { nil }
	handle.retrieval_callback = unsafe { nil }
	handle.log_callback = sandbox_log_callback
	handle.log_context = context
	handle.download_callback = sandbox_download_callback
	handle.download_context = context
	if C.chdir(unsafe { &char(stage.directory.str) }) != 0 {
		context.send_failure('cannot enter download sandbox: ${os.last_error().msg()}')
		C._exit(2)
	}
	handle.sandbox_setup_identity(stage.uid, stage.gid, stage.directory, true) or {
		context.send_failure(err.msg())
		C._exit(2)
	}
	diagnostics_offset := handle.diagnostics.len
	report := handle.download_files(stage.requests, stage.directory) or {
		context.send_diagnostics(handle.diagnostics[diagnostics_offset..])
		context.send_failure(err.msg())
		C._exit(2)
		return
	}
	context.send_diagnostics(handle.diagnostics[diagnostics_offset..])
	context.send(SandboxMessage{ kind: .result, updated: report.updated }) or { C._exit(2) }
	C._exit(0)
}

fn (mut handle Handle) run_download_worker(stage &SandboxStage) !SandboxOutcome {
	$if nspkg_libcurl ? {
		handle.initialize_downloads()!
	}
	mut pipes := [i32(0), 0]
	if C.v_alpm_callback_pipe(unsafe { &i32(pipes.data) }) != 0 { return os.last_error() }
	defer {
		for fd in pipes {
			if fd >= 0 && C.close(fd) != 0 {
				handle.diagnostics << 'could not close sandbox pipe: ${os.last_error().msg()}'
			}
		}
	}
	mut oldint := C.v_alpm_saved_signal{}
	mut oldquit := C.v_alpm_saved_signal{}
	mut oldmask := C.v_alpm_saved_mask{}
	if C.v_alpm_signal_ignore(C.SIGINT, &oldint) != 0 { return os.last_error() }
	defer {
		if C.v_alpm_signal_restore(C.SIGINT, &oldint) != 0 {
			handle.diagnostics << 'could not restore SIGINT handler: ${os.last_error().msg()}'
		}
	}
	if C.v_alpm_signal_ignore(C.SIGQUIT, &oldquit) != 0 { return os.last_error() }
	defer {
		if C.v_alpm_signal_restore(C.SIGQUIT, &oldquit) != 0 {
			handle.diagnostics << 'could not restore SIGQUIT handler: ${os.last_error().msg()}'
		}
	}
	if C.v_alpm_signal_block(C.SIGCHLD, &oldmask) != 0 { return os.last_error() }
	defer {
		if C.v_alpm_mask_restore(&oldmask) != 0 {
			handle.diagnostics << 'could not restore signal mask: ${os.last_error().msg()}'
		}
	}
	child := fork_process()
	if child < 0 { return os.last_error() }
	if child == 0 {
		handle.sandbox_worker_child(stage, pipes[1], &oldmask)
		C._exit(2)
	}
	if C.close(pipes[1]) != 0 {
		handle.diagnostics << 'could not close child pipe: ${os.last_error().msg()}'
	}
	pipes[1] = -1
	mut protocol := new_sandbox_protocol(stage.requests)
	mut failure := ''
	mut buffered := []u8{}
	mut block := []u8{len: 8192}
	mut interrupted_at := i64(0)
	mut killed := false
	for {
		if handle.download_control.interrupted != 0 {
			if interrupted_at == 0 {
				interrupted_at = time.now().unix_milli()
				C.kill(child, C.SIGINT)
			} else if !killed && time.now().unix_milli() - interrupted_at >= 2000 {
				C.kill(child, C.SIGKILL)
				killed = true
			}
		}
		ready := C.v_alpm_pipe_ready(pipes[0], 250)
		if ready < 0 && C.errno == C.EINTR { continue }
		if ready < 0 {
			failure = os.last_error().msg()
			break
		}
		if ready == 0 { continue }
		count := C.read(pipes[0], block.data, uint(block.len))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 {
			failure = os.last_error().msg()
			break
		}
		if count == 0 { break }
		for byte in block[..count] {
			if byte == `\n` {
				protocol.accept(mut handle, buffered.bytestr()) or {
					failure = err.msg()
					break
				}
				buffered.clear()
			} else {
				buffered << byte
				if buffered.len > sandbox_frame_limit {
					failure = 'oversized sandbox message'
					break
				}
			}
		}
		if failure != '' { break }
	}
	if failure != '' { C.kill(child, C.SIGKILL) }
	mut status := i32(0)
	for {
		if C.v_alpm_wait_child(child, &status, 0) >= 0 { break }
		if C.errno != C.EINTR { return os.last_error() }
	}
	if buffered.len != 0 && failure == '' { failure = 'truncated sandbox message' }
	if !protocol.finished && failure == '' { failure = 'download worker exited without a result' }
	if protocol.failure != '' && failure == '' { failure = protocol.failure }
	if C.v_alpm_exit_status(status) != 0 && failure == '' { failure = 'download worker failed' }
	interrupted := handle.download_control.interrupted != 0
	if interrupted { failure = 'download interrupted' }
	report := protocol.report(stage.parent) or {
		if failure == '' { failure = err.msg() }
		DownloadReport{}
	}
	return SandboxOutcome{
		report:      report
		failure:     failure
		signal:      if interrupted {
			i32(0)
		} else {
			C.v_alpm_term_signal(status)
		}
		interrupted: interrupted
	}
}
