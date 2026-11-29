module localefixtures

import os

fn word(mut output []u8, value u32) {
	for shift in 0 .. 4 { output << u8(value >> (shift * 8)) }
}

// an independent GNU MO writer keeps catalogs private to each test process.
pub fn write(path string, messages map[string]string) ! {
	mut values := messages.clone()
	values[''] = 'Content-Type: text/plain; charset=UTF-8\nLanguage: zz\n'
	keys := values.keys().sorted()
	start := u32(28 + keys.len * 16)
	mut originals := []u8{}
	mut original_table := []u8{}
	for key in keys {
		word(mut original_table, u32(key.len))
		word(mut original_table, start + u32(originals.len))
		originals << key.bytes()
		originals << u8(0)
	}
	mut translations := []u8{}
	mut translated_table := []u8{}
	for key in keys {
		text := values[key]
		word(mut translated_table, u32(text.len))
		word(mut translated_table, start + u32(originals.len + translations.len))
		translations << text.bytes()
		translations << u8(0)
	}
	mut output := []u8{}
	for value in [u32(0x950412de), 0, u32(keys.len), 28, u32(28 + keys.len * 8), 0, 0] {
		word(mut output, value)
	}
	output << original_table
	output << translated_table
	output << originals
	output << translations
	os.mkdir_all(os.dir(path))!
	os.write_file_array(path, output)!
}
