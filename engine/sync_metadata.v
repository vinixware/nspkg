// util.c archive_fgets retains block boundaries and returns a final partial line.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

struct SyncMetadataInput {
mut:
	reader     &ArchiveReader = unsafe { nil }
	block      voidptr
	block_size uint
	position   uint
	eof        bool
	value      string
	pending    []u8
}

struct SyncFilenameError {
	message string
}

fn (problem SyncFilenameError) msg() string { return problem.message }

fn (problem SyncFilenameError) code() int { return 0 }

// The view is valid until the next read. Copy strings retained by a package.
fn (mut input SyncMetadataInput) next_view() !bool {
	input.pending.clear()
	for {
		if input.position == input.block_size {
			if input.eof { return false }
			mut block := voidptr(unsafe { nil })
			mut size := uint(0)
			mut offset := i64(0)
			status := C.archive_read_data_block(input.reader.handle, &block, &size, &offset)
			if status < C.ARCHIVE_OK { return input.reader.archive_error('read archive metadata') }
			input.block = block
			input.block_size = size
			input.position = 0
			input.eof = status == C.ARCHIVE_EOF
			if size == 0 {
				input.value = if input.pending.len == 0 {
					''
				} else {
					metadata_line_view(unsafe { tos(input.pending.data, input.pending.len) })
				}
				return true
			}
		}
		remaining := unsafe { tos(&u8(input.block) + input.position, int(input.block_size - input.position)) }
		// archive_fgets searches for newline before considering embedded NULs.
		newline := remaining.index_u8(`\n`)
		end := if newline < 0 { remaining.index_u8(0) } else { newline }
		width := if end < 0 { remaining.len } else { end }
		// keep a bounded line even for the source's unchecked first allocation.
		if input.pending.len + width + 1 > 512 * 1024 {
			return error('archive metadata line exceeds 512 KiB')
		}
		input.position += uint(width)
		if end >= 0 {
			input.position++
			if input.pending.len == 0 {
				input.value = metadata_line_view(unsafe { tos(remaining.str, width) })
				return true
			}
			input.pending << unsafe { remaining.str.vbytes(width) }
			input.value = metadata_line_view(unsafe { tos(input.pending.data, input.pending.len) })
			return true
		}
		input.pending << unsafe { remaining.str.vbytes(width) }
	}
	return false
}

fn (mut input SyncMetadataInput) next() !bool {
	if !input.next_view()! { return false }
	input.value = input.value.clone()
	return true
}

fn (mut input SyncMetadataInput) required_view() !string {
	if !input.next_view()! { return error('missing sync metadata value') }
	return input.value
}

fn (mut pkg Package) sync_metadata_log(level LogLevel, message string) {
	if pkg.owner != unsafe { nil } { pkg.owner.log(level, message) }
}

fn (pkg &Package) sync_database_name() string {
	if pkg.database != unsafe { nil } { return pkg.database.name }
	return ''
}

@[manualfree]
fn (mut pkg Package) parse_sync_list(mut input SyncMetadataInput, field MetadataField, mut values []string) ! {
	defer {
		// Dependencies and extended data copy their components during conversion.
		if field !in [.groups, .license, .files] {
			for mut value in values {
				unsafe { value.free() }
			}
		}
		values.clear()
	}
	for {
		if !input.next()! { return error('missing sync metadata value') }
		if input.value == '' { break }
		values << input.value
	}
	pkg.apply_metadata_list(field, values)!
}

@[manualfree]
fn (mut pkg Package) parse_sync_description(mut reader ArchiveReader) ! {
	mut input := SyncMetadataInput{ reader: unsafe { &reader } }
	mut values := []string{}
	unsafe {
		values.flags.set(.noslices)
		input.pending.flags.set(.noslices)
	}
	defer {
		values.clear()
		unsafe {
			values.free()
			input.pending.free()
		}
	}
	for input.next_view()! {
		key := input.value
		if key == '' { continue }
		field := metadata_field(.sync_db, key)
		if field.scalar() {
			pkg.apply_metadata_scalar(field, input.required_view()!)!
			continue
		}
		if field == .unknown {
			pkg.diagnostics << 'unknown metadata key: ${key}'
			pkg.sync_metadata_log(.warning, localized_message("%s: unknown key '%s' in sync database\n", pkg.name, key.clone()))
			for input.required_view()! != '' {
			}
			continue
		}
		pkg.parse_sync_list(mut input, field, mut values)!
	}
}
