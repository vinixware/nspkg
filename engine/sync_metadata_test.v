module engine

import nspkg.tests.archivefixtures
import os

fn test_sync_metadata_lines_own_their_archive_bytes() ! {
	mut block := 'first\x00ignored\n\nsecond\n'.bytes()
	mut input := SyncMetadataInput{ block: block.data, block_size: uint(block.len), eof: true }
	mut lines := []string{}
	for input.next()! { lines << input.value }
	for mut byte in block { byte = `x` }
	gc_collect()
	assert lines == ['first', '', 'second']
}

fn test_sync_metadata_fragmented_lines_survive_buffer_reuse_and_close() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-sync-lines-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	expected := ['first', '', 'a'.repeat(384 * 1024), 'b'.repeat(96 * 1024), '', 'final']
	for compressed in [false, true] {
		path := os.join_path(dir, '${compressed}.db')
		archivefixtures.write(path, [archivefixtures.Entry{ name: 'app-1-1/desc', text: expected.join('\n') }], compressed)!
		mut reader := open_archive(path)!
		defer { reader.close() or { eprintln(err) } }
		assert !reader.next_record()!.eof
		mut input := SyncMetadataInput{ reader: &reader }
		mut lines := []string{}
		for input.next()! { lines << input.value }
		reader.close()!
		gc_collect()
		assert lines == expected
	}
}

fn test_sync_package_fields_survive_temporary_buffer_reuse() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-sync-owned-values-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut entries := []archivefixtures.Entry{}
	for i in 0 .. 64 {
		name := 'package-${i:03}'
		fields := {
			'%NAME%':       [name]
			'%VERSION%':    ['1-1']
			'%FILENAME%':   ['${name}-1-1-any.pkg.tar.zst']
			'%BASE%':       ['base-${i:03}']
			'%DESC%':       ['description-${i:03}']
			'%URL%':        ['https://example.test/${i:03}']
			'%ARCH%':       ['x86_64']
			'%PACKAGER%':   ['packager-${i:03}']
			'%MD5SUM%':     ['md5-${i:03}']
			'%SHA256SUM%':  ['sha-${i:03}']
			'%PGPSIG%':     ['sig-${i:03}']
			'%GROUPS%':     ['group-${i:03}']
			'%LICENSE%':    ['license-${i:03}']
			'%DEPENDS%':    ['dep-${i:03}>=1']
			'%OPTDEPENDS%': ['optional-${i:03}: retained hint']
			'%PROVIDES%':   ['virtual-${i:03}=1']
			'%DATA%':       ['kind=type-${i:03}']
			'%FILES%':      ['usr/bin/tool-${i:03}']
		}
		mut sections := []string{}
		for key, values in fields { sections << key + '\n' + values.join('\n') + '\n\n' }
		entries << archivefixtures.Entry{ name: '${name}-1-1/desc', text: sections.join('') }
	}
	for compressed in [false, true] {
		path := os.join_path(dir, '${compressed}.db')
		archivefixtures.write(path, entries, compressed)!
		db := read_sync_database(path, 'core')!
		gc_collect()
		for i in 0 .. 64 {
			name := 'package-${i:03}'
			pkg := db.get_pkg(name) or { return error('missing package ${name}') }
			assert pkg.name == name
			assert pkg.version == '1-1'
			assert pkg.filename == '${name}-1-1-any.pkg.tar.zst'
			assert pkg.base == 'base-${i:03}'
			assert pkg.desc == 'description-${i:03}'
			assert pkg.url == 'https://example.test/${i:03}'
			assert pkg.architecture == 'x86_64'
			assert pkg.packager == 'packager-${i:03}'
			assert pkg.md5sum == 'md5-${i:03}'
			assert pkg.sha256sum == 'sha-${i:03}'
			assert pkg.base64_sig == 'sig-${i:03}'
			assert pkg.groups == ['group-${i:03}']
			assert pkg.licenses == ['license-${i:03}']
			assert pkg.depends[0].compute_string() == 'dep-${i:03}>=1'
			assert pkg.optdepends[0].compute_string() == 'optional-${i:03}: retained hint'
			assert pkg.provides[0].compute_string() == 'virtual-${i:03}=1'
			assert pkg.xdata[0].name == 'kind'
			assert pkg.xdata[0].value == 'type-${i:03}'
			assert pkg.files[0].name == 'usr/bin/tool-${i:03}'
		}
	}
}

fn sync_metadata_parse_error(path string) IError {
	mut reader := open_archive(path) or { return err }
	defer { reader.close() or { eprintln(err) } }
	entry := reader.next_record() or { return err }
	assert !entry.eof
	mut pkg := Package{ name: 'app', version: '1-1', origin: .sync_db }
	pkg.parse_sync_description(mut reader) or { return err }
	return error('expected invalid xdata')
}

fn test_sync_metadata_error_survives_temporary_cleanup() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-sync-owned-error-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	path := os.join_path(dir, 'core.db')
	archivefixtures.write(path, [archivefixtures.Entry{ name: 'app-1-1/desc', text: '%DATA%\ninvalid-item\n\n' }], true)!
	problem := sync_metadata_parse_error(path)
	gc_collect()
	assert problem.msg() == 'invalid extended package data: invalid-item'
}
