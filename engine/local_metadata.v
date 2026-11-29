// be_local.c uses a persistent fgets(1024) buffer, including after end of input.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os

fn C.clearerr(&C.FILE)

struct LocalMetadataInput {
	text string
mut:
	stream   &C.FILE = unsafe { nil }
	position int
	buffer   [1024]u8
	eof      bool
}

fn (mut input LocalMetadataInput) next() !bool {
	if input.stream != unsafe { nil } {
		saved_errno := C.errno
		saved_error := C.ferror(input.stream)
		for {
			result := C.fgets(unsafe { &char(&input.buffer[0]) }, 1024, input.stream)
			input.eof = C.feof(input.stream) != 0
			if result != unsafe { nil } { break }
			if input.eof { return false }
			if C.errno != C.EINTR { return os.last_error() }
			C.errno = saved_errno
			if saved_error == 0 { C.clearerr(input.stream) }
		}
	} else {
		if input.position >= input.text.len {
			input.eof = true
			return false
		}
		mut end := int_min(input.position + 1023, input.text.len)
		for at in input.position .. end {
			if input.text[at] == `\n` {
				end = at + 1
				break
			}
		}
		width := end - input.position
		for at in 0 .. width { input.buffer[at] = input.text[input.position + at] }
		input.buffer[width] = 0
		input.eof = width < 1023 && end == input.text.len && input.text[end - 1] != `\n`
		input.position = end
	}
	mut end := 0
	for end < input.buffer.len && input.buffer[end] != 0 { end++ }
	for end > 0 && input.buffer[end - 1] == `\n` { end-- }
	input.buffer[end] = 0
	return true
}

fn (input &LocalMetadataInput) line_view() string {
	return metadata_line_view(unsafe { tos(&input.buffer[0], input.buffer.len) })
}

fn (input &LocalMetadataInput) line() string {
	return input.line_view().clone()
}

fn (mut input LocalMetadataInput) close() ! {
	if input.stream == unsafe { nil } { return }
	stream := input.stream
	input.stream = unsafe { nil }
	if C.fclose(stream) != 0 { return os.last_error() }
}

fn (pkg &Package) local_metadata_log(level LogLevel, message string) {
	if pkg.owner != unsafe { nil } { pkg.owner.log(level, message) }
}

fn (pkg &Package) local_metadata_file(name string) !LocalMetadataInput {
	path := os.join_path(pkg.local_path, name)
	stream := C.fopen(unsafe { &char(path.str) }, c'r')
	if stream == unsafe { nil } {
		reason := os.last_error().msg()
		pkg.local_metadata_log(.error, localized_message('could not open file %s: %s\n', path, reason))
		return error(reason)
	}
	return LocalMetadataInput{ stream: stream }
}

fn (mut pkg Package) parse_local_description(mut input LocalMetadataInput) ! {
	for !input.eof {
		input.next()!
		key := input.line_view()
		if key == '' { continue }
		field := metadata_field(.local_db, key)
		if field == .unknown {
			pkg.diagnostics << 'unknown metadata key: ${key}'
			pkg.local_metadata_log(.warning, localized_message("%s: unknown key '%s' in local database\n", pkg.name, key))
		}
		if field.scalar() {
			input.next()!
			pkg.apply_metadata_scalar(field, input.line_view())!
			continue
		}
		mut values := []string{}
		for {
			more := input.next() or {
				// these lists append directly; validation/xdata use temporary lists.
				if field !in [.unknown, .validation, .xdata] {
					pkg.apply_metadata_list(field, values)!
				}
				return err
			}
			if !more { break }
			value := input.line_view()
			if value == '' { break }
			if field != .unknown { values << value.clone() }
		}
		if field != .unknown { pkg.apply_metadata_list(field, values)! }
	}
}

fn (mut pkg Package) parse_local_file_records(mut input LocalMetadataInput) ! {
	for input.next()! {
		key := input.line_view()
		field := metadata_fields[key] or { continue }
		if field !in [.files, .backup] { continue }
		mut values := []string{}
		for {
			more := input.next() or {
				pkg.apply_metadata_list(field, values)!
				return err
			}
			if !more { break }
			value := input.line()
			if value == '' { break }
			values << value
		}
		pkg.apply_metadata_list(field, values)!
	}
}
