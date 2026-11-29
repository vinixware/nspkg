module engine

fn test_local_metadata_lines_survive_buffer_reuse_and_eof() ! {
	mut input := LocalMetadataInput{ text: 'first\x00ignored\nsecond\n' }
	assert input.next()!
	first := input.line()
	assert first == 'first'
	assert input.next()!
	second := input.line()
	assert second == 'second'
	assert !input.next()!
	assert input.line() == 'second'
	gc_collect()
	assert first == 'first'
	assert second == 'second'
}

fn test_local_metadata_line_stays_within_fixed_buffer() {
	input := LocalMetadataInput{ buffer: [1024]u8{init: `x`} }
	assert input.line() == 'x'.repeat(1024)
	assert LocalMetadataInput{}.line() == ''
}
