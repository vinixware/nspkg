module coracle

import nspkg.engine
import nspkg.tests.archivefixtures
import compress.gzip
import os

fn test_native_package_archive_matches_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-package-parity-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	info := os.read_file(os.join_path(@VMODROOT, 'tests', 'fixtures', 'pkginfo'))!
	mtree_text := '#mtree\n/set type=file uid=12 gid=34 mode=0640\n./.INSTALL size=0\n./usr type=dir mode=0755\n./usr/bin type=dir mode=0755\n./usr/bin/widget size=42 time=1234.0\n./usr/bin/link type=link link=widget\n'
	for compressed in [false, true] {
		for mtree in ['', 'invalid mtree', mtree_text, gzip.compress(mtree_text.bytes())!.bytestr()] {
			path := os.join_path(dir, 'widget.pkg.tar')
			mut entries := [
				archivefixtures.Entry{ name: 'etc/widget.conf', text: 'config' },
				archivefixtures.Entry{ name: '.INSTALL', text: 'post_install() { :; }' },
				archivefixtures.Entry{ name: '.PKGINFO', text: info },
				archivefixtures.Entry{ name: '.CHANGELOG', text: 'version one\n' },
			]
			if mtree != '' { entries << archivefixtures.Entry{ name: '.MTREE', text: mtree } }
			entries << [archivefixtures.Entry{ name: 'usr/bin', directory: true },
				archivefixtures.Entry{ name: 'usr/bin/widget', text: 'payload', mode: 0o755 },
				archivefixtures.Entry{ name: 'usr/bin/link', symlink: 'widget' }]
			archivefixtures.write(path, entries, compressed)!
			for full in [false, true] {
				pkg := engine.read_package_archive(path, full)!
				handle := initialize('/', dir)!
				old := handle.pkg_load(path, if full { 1 } else { 0 }, 0)!
				assert pkg.name == old.get_name()
				assert pkg.version == old.get_version()
				assert pkg.desc == old.get_desc()
				assert pkg.base == old.get_base()
				assert pkg.filename == old.get_filename()
				assert pkg.size == old.get_size()
				assert pkg.isize == old.get_isize()
				assert pkg.build_date == i64(old.get_build_date())
				assert pkg.scriptlet == old.has_scriptlet()
				assert int(pkg.validation) == int(old.get_validation())
				assert pkg.files.map(it.name) == old.get_files().names()
				files := old.get_files()
				for index, file in pkg.files {
					other := unsafe { files.files[index] }
					assert file.size == other.size
					assert file.mode == other.mode
				}
				changelog := pkg.read_changelog()!
				assert changelog.found
				stream := old.changelog_open()
				assert stream != unsafe { nil }
				mut buffer := []u8{len: 100}
				count := old.changelog_read(buffer.data, uint(buffer.len), stream)
				assert changelog.data == buffer[..int(count)]
				old.changelog_close(stream)!
				old.free_pkg()!
				handle.release()!
			}
		}
	}
}

fn test_installed_mtree_and_public_iterator() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-installed-mtree-${os.getpid()}')
	entry_path := os.join_path(dir, 'local', 'foo-1-1')
	os.mkdir_all(entry_path)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	os.write_file(os.join_path(dir, 'local', 'ALPM_DB_VERSION'), '9\n')!
	os.write_file(os.join_path(entry_path, 'desc'), '%NAME%\nfoo\n\n%VERSION%\n1-1\n\n')!
	native := engine.read_local_database(os.join_path(dir, 'local'))!
	pkg := native.get_pkg('foo') or { return error('missing installed native package') }
	assert !pkg.read_package_mtree()!.found
	assert !pkg.read_changelog()!.found
	mtree := '#mtree\n/set type=file uid=12 gid=34 mode=0640\n./foo size=42 time=1234 sha256digest=' + 'ab'.repeat(32) + '\n./alias type=link link=foo\n'
	os.write_file_array(os.join_path(entry_path, 'mtree'), gzip.compress(mtree.bytes())!)!
	os.write_file(os.join_path(entry_path, 'changelog'), 'release one\n')!
	contents := pkg.read_package_mtree()!
	assert contents.found
	assert contents.entries.len == 2
	assert contents.entries[0].sha256 == 'ab'.repeat(32)
	assert contents.entries[1].sha256 == ''
	assert pkg.read_changelog()!.data.bytestr() == 'release one\n'
	handle := initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	db := handle.get_localdb()!
	old := db.get_pkg('foo') or { return error('missing installed C package') }
	archive := old.mtree_open()
	assert archive != unsafe { nil }
	defer { old.mtree_close(archive) or { eprintln(err) } }
	mut entry := &C.Archive_entry(unsafe { nil })
	mut index := 0
	for old.mtree_step(archive, &entry)! {
		assert entry != unsafe { nil }
		record := contents.entries[index]
		assert record.path == unsafe { cstring_to_vstring(C.archive_entry_pathname(entry)) }.trim_string_left('./')
		assert record.size == C.archive_entry_size(entry)
		assert record.mode == C.archive_entry_mode(entry)
		assert record.uid == C.archive_entry_uid(entry)
		assert record.gid == C.archive_entry_gid(entry)
		assert record.mtime == C.archive_entry_mtime(entry)
		index++
	}
	assert index == contents.entries.len
	if _ := old.mtree_step(unsafe { nil }, &entry) {
		assert false, 'accepted a null archive'
	}
}
