module engine

import nspkg.tests.archivefixtures
import os

fn test_sync_database_archive_loading() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-sync-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	for compressed in [false, true] {
		path := os.join_path(dir, '${compressed}.db')
		archivefixtures.write(path, [
			archivefixtures.Entry{ name: 'foo-bar-1-2/', directory: true },
			archivefixtures.Entry{ name: 'zebra-2-1/desc', text: '%NAME%\nzebra\n\n%VERSION%\n2-1\n\n%DESC%\nA zebra\n\n' },
			archivefixtures.Entry{ name: 'foo-bar-1-2/desc', text: '%NAME%\nfoo-bar\n\n%VERSION%\n1-2\n\n%FILENAME%\nfoo-bar-1-2-any.pkg.tar.zst\n\n%CSIZE%\n1234\n\n%ISIZE%\n5678\n\n%SHA256SUM%\nabc123\n\n' },
			archivefixtures.Entry{ name: 'foo-bar-1-2/depends', text: '%DEPENDS%\nlibc>=2\n\n%PROVIDES%\nvirtual-foo=1\n\n' },
			archivefixtures.Entry{ name: 'foo-bar-1-2/files', text: '%FILES%\nusr/bin/foo\netc/foo.conf\n\n' },
		], compressed)!
		db := read_sync_database(path, 'core')!
		assert db.packages.map(it.name) == ['foo-bar', 'zebra']
		pkg := db.get_pkg('foo-bar') or { return error('missing sync package') }
		assert pkg.version == '1-2'
		assert pkg.filename == 'foo-bar-1-2-any.pkg.tar.zst'
		assert pkg.size == 1234
		assert pkg.isize == 5678
		assert pkg.validation == 4
		assert pkg.files.map(it.name) == ['etc/foo.conf', 'usr/bin/foo']
		assert pkg.depends[0].compute_string() == 'libc>=2'
		assert pkg.satisfies(dep_from_string('virtual-foo>=1'))
		assert db.get_pkg('missing') == none
		zebra := db.get_pkg('zebra') or { return error('missing zebra') }
		assert zebra.validation == 1
	}
}

fn test_invalid_archives_and_metadata_fail() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-bad-sync-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	path := os.join_path(dir, 'bad.db')
	for text in ['%FILENAME%\n../bad.pkg.tar.zst\n\n', '%DEPENDS%\nfoo', '%DATA%\nno-equals\n\n',
		'%DESC%\n' + 'x'.repeat(512 * 1024 + 1) + '\n\n'] {
		archivefixtures.write(path, [archivefixtures.Entry{ name: 'foo-1-1/desc', text: text }], false)!
		if _ := read_sync_database(path, 'core') {
			assert false, 'accepted invalid metadata'
		}
	}
	archivefixtures.write(path, [archivefixtures.Entry{ name: 'invalid/desc', text: '' }], false)!
	if _ := read_sync_database(path, 'core') {
		assert false, 'accepted an invalid package entry'
	}
	bytes := archivefixtures.tar_bytes([archivefixtures.Entry{ name: 'foo-1-1/desc', text: '%DESC%\n' + 'x'.repeat(2000) + '\n\n' }])
	os.write_file_array(path, bytes[..700])!
	if _ := read_sync_database(path, 'core') {
		assert false, 'accepted a truncated archive'
	}
	os.write_file(path, 'not an archive')!
	if _ := read_sync_database(path, 'core') {
		assert false
	}
	if _ := read_sync_database(path + '-missing', 'core') {
		assert false
	}
	// archive_fgets supplies an empty final line after a newline-terminated value.
	archivefixtures.write(path, [archivefixtures.Entry{ name: 'foo-1-1/desc', text: '%DEPENDS%\nbar\n' }], false)!
	complete := read_sync_database(path, 'core')!
	pkg := complete.get_pkg('foo') or { return error('missing newline-terminated package') }
	assert pkg.depends.map(it.compute_string()) == ['bar']
}

fn check_sync_reader_gc_restoration(path string, invalid bool, already_disabled bool) ! {
	if already_disabled { gc_disable() }
	defer { if already_disabled { gc_enable() } }
	before := gc_is_enabled()
	if invalid {
		if _ := read_sync_database(path, 'core') {
			assert false, 'accepted invalid metadata'
		}
	} else {
		db := read_sync_database(path, 'core')!
		assert db.packages.len == 1
	}
	assert gc_is_enabled() == before
}

fn test_sync_reader_restores_collection_on_success_error_and_nested_disable() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-sync-gc-state-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	before := gc_is_enabled()
	for invalid in [false, true] {
		path := os.join_path(dir, '${invalid}.db')
		archivefixtures.write(path, [archivefixtures.Entry{
			name: 'app-1-1/desc'
			text: if invalid { '%FILENAME%\n../invalid\n\n' } else { '%DESC%\nkept\n\n' }
		}], true)!
		for already_disabled in [false, true] {
			check_sync_reader_gc_restoration(path, invalid, already_disabled)!
			assert gc_is_enabled() == before
		}
	}
}

fn test_sync_reader_keeps_large_cache_alive_across_collections() ! {
	dir := os.join_path(os.vtmp_dir(), 'native-sync-large-cache-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut entries := []archivefixtures.Entry{cap: 10000}
	for i in 0 .. 10000 {
		name := 'package-${i:05}'
		entries << archivefixtures.Entry{
			name: '${name}-1-1/desc'
			text: '%DESC%\ndescription-${i:05}\n\n%DEPENDS%\nlib-${i:05}>=1\n\n'
		}
	}
	path := os.join_path(dir, 'core.db')
	archivefixtures.write(path, entries, true)!
	before := gc_is_enabled()
	db := read_sync_database(path, 'core')!
	assert gc_is_enabled() == before
	gc_collect()
	assert db.packages.len == entries.len
	for i in 0 .. entries.len {
		name := 'package-${i:05}'
		pkg := db.get_pkg(name) or { return error('missing package ${name}') }
		assert pkg.name == name
		assert pkg.version == '1-1'
		assert pkg.desc == 'description-${i:05}'
		assert pkg.depends[0].compute_string() == 'lib-${i:05}>=1'
	}
}
