module nspkg

import nspkg.tests.installfixtures
import nspkg.tests.archivefixtures
import os

fn test_native_public_api_owns_borrowed_views_and_reopens_installed_metadata() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-native-public-api-${os.getpid()}')
	defer { os.rmdir_all(base) or { eprintln(err) } }
	fixture := installfixtures.create(base, installfixtures.Scenario{ name: 'public-api', mtree: true, local_text: 'custom' })!
	handle := initialize(fixture.root, fixture.db)!
	defer { handle.release() or { eprintln(err) } }
	handle.option_add_cachedir(fixture.cache)!
	db := handle.get_localdb()!
	assert db == handle.get_localdb()!
	installed := db.get_pkg('app') or { return error('missing installed package') }
	assert installed == db.get_pkg('app')?
	assert installed.get_db()! == db
	assert installed.get_handle() == handle
	group := db.get_group('old-group') or { return error('missing group') }
	assert group == db.get_group('old-group')?
	assert installed.get_backup() == installed.get_backup()
	original_files := installed.get_files()
	original_file := original_files.contains('etc/app.conf') or { return error('missing config file') }
	assert installed.get_files() == original_files
	assert installed.get_files().contains('etc/app.conf')? == original_file
	assert original_files.contains('etc/app.conf/extra') == none
	assert original_files.contains('missing') == none
	mut cache := db.get_pkgcache() or { return error('missing cache') }
	assert cache.pkgs() == [installed]
	assert cache == db.get_pkgcache()?
	handle.option_add_ignore_pkg('a*')!
	assert handle.pkg_should_ignore(installed) == 1
	handle.option_remove_ignore_pkg('a*')!
	assert handle.pkg_should_ignore(installed) == 0
	dep := dep_from_string('helper=2')
	defer { dep.free() }
	handle.option_add_assumeinstalled(dep)!
	mut assumed := option_get_assume_installed(handle) or { return error('missing assumed dependency') }
	assert assumed.depends()[0].compute_string() == 'helper=2'
	handle.option_remove_assumeinstalled(dep)!
	assert option_get_assume_installed(handle) == none
	pkg := handle.pkg_load(fixture.archives[0], 1, 0)!
	assert pkg.get_name() == 'app'
	assert pkg.get_version() == '2-1'
	assert pkg.get_origin() == .file
	assert pkg.get_files().names() == ['etc/', 'etc/app.conf', 'usr/', 'usr/bin/', 'usr/bin/app']
	mut dependencies := pkg.get_depends()
	assert dependencies.depends()[0].compute_string() == 'missing-dep>=1'
	stream := pkg.changelog_open()
	assert stream != unsafe { nil }
	mut buffer := []u8{len: 32}
	count := pkg.changelog_read(buffer.data, uint(buffer.len), stream)
	assert buffer[..int(count)].bytestr() == 'release\x00notes\n'
	assert pkg.changelog_read(buffer.data, uint(buffer.len), stream) == 0
	pkg.changelog_close(stream)!
	handle.trans_init(.no_deps | .no_conflicts | .no_scriptlet | .no_hooks)!
	handle.add_pkg(pkg)!
	handle.trans_prepare()!.free()
	handle.trans_commit()!.free()
	handle.trans_release()!
	after := db.get_pkg('app') or { return error('missing committed package') }
	assert after != installed
	refreshed := db.get_pkgcache() or { return error('missing refreshed cache') }
	assert refreshed.get_pkg()? == after
	assert cache.get_pkg()? == installed
	assert refreshed == db.get_pkgcache()?
	assert after.get_version() == '2-1'
	assert after.get_reason() == .depend
	assert after.get_db()! == db
	assert after.get_files().contains('usr/bin/app') != none
	assert unsafe { cstring_to_vstring(original_file.name) } == 'etc/app.conf'
	archive := after.mtree_open()
	assert archive != unsafe { nil }
	mut entry := &C.Archive_entry(unsafe { nil })
	mut entries := 0
	for after.mtree_step(archive, &entry)! { entries++ }
	assert entries == 6
	after.mtree_close(archive)!
}

fn test_native_public_signature_bytes_are_owned_and_lengths_are_propagated() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-native-signature-bytes-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	path := os.join_path(base, 'p.pkg.tar')
	archivefixtures.write(path, [archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = p\npkgver = 1-1\n' }], false)!
	os.write_file(path + '.sig', 'abc\x00def')!
	handle := initialize('/', base)!
	defer { handle.release() or { eprintln(err) } }
	pkg := handle.pkg_load(path, 1, 0)!
	defer { pkg.free_pkg() or { eprintln(err) } }
	mut length := uint(0)
	data := pkg.get_sig(&length)!
	defer { C.free(data) }
	assert length == 7
	assert unsafe { data.vbytes(int(length)) } == 'abc\x00def'.bytes()
	assert pkg.get_db() == none
}

fn make_unmanaged_public_cache(root string, database string) !&List {
	handle := initialize(root, database)!
	db := handle.get_localdb()!
	return db.get_pkgcache() or { return error('missing cache') }
}

fn test_unmanaged_borrowed_lists_retain_the_handle_across_gc() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-native-borrowed-gc-${os.getpid()}')
	defer { os.rmdir_all(base) or { eprintln(err) } }
	fixture := installfixtures.create(base, installfixtures.Scenario{ name: 'gc' })!
	list := make_unmanaged_public_cache(fixture.root, fixture.db)!
	gc_collect()
	pkg := list.get_pkg() or { return error('lost borrowed package') }
	assert pkg.get_name() == 'app'
	handle := pkg.get_handle()
	handle.release()!
}
