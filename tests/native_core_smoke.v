module main

import engine
import os
import tests.archivefixtures
import tests.signaturefixtures

// compile with only this repository and vlib on the module path.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	pkg := engine.parse_pkginfo('pkgname = native-smoke\npkgver = 1-1\nprovides = virtual=1\n')!
	assert pkg.satisfies(engine.dep_from_string('virtual>=1'))
	mtree := engine.read_mtree('#mtree\n./file type=file size=3 mode=0644 uid=1 gid=2\n'.bytes())!
	assert mtree.len == 1
	assert mtree[0].path == 'file'
	assert mtree[0].size == 3
	assert mtree[0].uid == 1
	assert mtree[0].sha256 == ''
	dir := os.join_path(os.vtmp_dir(), 'alpm-native-smoke-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	mut handle := engine.initialize('/', dir)!
	defer { handle.release() or { eprintln(err) } }
	os.mkdir_all(os.join_path(dir, 'local', 'native-smoke-1-1'))!
	os.write_file(os.join_path(dir, 'local', 'native-smoke-1-1', 'desc'), '%DESC%\nNative application\n\n%GROUPS%\nsmoke\n\n')!
	mut db := handle.local_database()!
	assert db.search(['application'])!.map(it.name) == ['native-smoke']
	assert db.group_cache()!.map(it.name) == ['smoke']
	mut installed := db.get_pkg('native-smoke') or { return error('missing package') }
	handle.add_string_list(.ignore_groups, 'smoke')!
	assert handle.should_ignore(mut installed)!
	assert handle.remove_string_list(.ignore_groups, 'smoke')!
	assert !handle.should_ignore(mut installed)!
	installed.set_reason(.depend)!
	assert os.read_file(os.join_path(dir, 'local', 'native-smoke-1-1', 'desc'))!.contains('%REASON%\n1\n\n')
	installed.set_reason(.explicit)!
	mut sync := handle.register_syncdb('missing', 0)!
	assert sync.get_valid()!
	mut provider := engine.parse_pkginfo('pkgname = provider\npkgver = 1-1\nprovides = virtual=2\n')!
	mut consumer := engine.parse_pkginfo('pkgname = consumer\npkgver = 1-1\ndepend = virtual>=2\n')!
	assert engine.check_dependencies([], [], [&consumer], engine.DependencyCheckOptions{}).len == 1
	assert engine.check_dependencies([], [], [&consumer, &provider], engine.DependencyCheckOptions{}).len == 0
	assert engine.order_dependencies([&consumer, &provider], [], [], false).packages.map(it.name) == [
		'provider',
		'consumer',
	]
	handle.start_transaction(.nolock)!
	handle.remove_package(installed)!
	assert handle.prepare_transaction()!.success
	assert handle.transaction_state()! == .prepared
	handle.release_transaction()!
	smoke_removal_execution(dir)!
	archive_path := os.join_path(dir, 'archive-smoke.pkg.tar')
	archivefixtures.write(archive_path, [archivefixtures.Entry{ name: '.PKGINFO', text: 'pkgname = archive-smoke\npkgver = 1-1\n' }], false)!
	home := os.join_path(dir, 'keyring')
	ring := signaturefixtures.create(home)!
	defer { signaturefixtures.cleanup(home) or { eprintln(err) } }
	ring.sign(archive_path, [ring.fingerprint], false)!
	handle.set_string_option(.gpgdir, home)!
	download_dir := os.join_path(dir, 'downloads')
	os.mkdir(download_dir)!
	assert handle.interrupt_downloads_async() == 0
	handle.add_string_list(.cache_dirs, download_dir)!
	handle.set_integer_option(.remote_file_siglevel, 1)!
	fetched := handle.fetch_package_urls(['file://' + archive_path])!
	assert fetched == [os.join_path(download_dir, 'archive-smoke.pkg.tar')]
	archive_pkg := handle.load_package(fetched[0], true, 1)!
	assert archive_pkg.validation == 8
	handle.start_transaction(.download_only)!
	handle.add_package(archive_pkg)!
	assert handle.prepare_transaction()!.success
	assert handle.transaction_add()!.map(it.name) == ['archive-smoke']
	assert handle.check_file_conflicts()!.success
	handle.commit_transaction()!
	assert handle.transaction_state()! == .downloading
	handle.release_transaction()!
	repo_dir := os.join_path(dir, 'repo')
	os.mkdir(repo_dir)!
	repo_path := os.join_path(repo_dir, 'smoke.db')
	archivefixtures.write(repo_path, [archivefixtures.Entry{ name: 'repo-smoke-1-1/desc', text: '%DESC%\nNative repository\n\n' }], false)!
	ring.sign(repo_path, [ring.fingerprint], false)!
	mut repository := handle.register_syncdb('smoke', 1024)!
	repository.add_server('file://' + repo_dir, false)!
	assert handle.update_databases([repository], false)!
	assert repository.package_cache()!.map(it.name) == ['repo-smoke']
	assert handle.update_databases([repository], false)!
	assert !os.exists(handle.lockfile)
	println('native core smoke passed')
}

fn smoke_removal_execution(base string) ! {
	root := os.join_path(base, 'removal-root')
	dbpath := os.join_path(base, 'removal-db')
	entry := os.join_path(dbpath, 'local', 'removed-1-1')
	os.mkdir_all(root)!
	os.mkdir_all(entry)!
	os.write_file(os.join_path(dbpath, 'local', 'ALPM_DB_VERSION'), '9\n')!
	os.write_file(os.join_path(entry, 'desc'), '%DESC%\nNative removal\n\n')!
	os.write_file(os.join_path(entry, 'files'), '%FILES%\npayload\n\n')!
	os.write_file(os.join_path(root, 'payload'), 'remove me')!
	mut handle := engine.initialize(root, dbpath)!
	defer { handle.release() or { eprintln(err) } }
	mut db := handle.local_database()!
	pkg := db.get_pkg('removed') or { return error('missing removal fixture') }
	handle.start_transaction(.no_hooks | .no_scriptlet)!
	defer { handle.release_transaction() or { eprintln(err) } }
	handle.remove_package(pkg)!
	assert handle.prepare_transaction()!.success
	handle.commit_transaction()!
	assert !os.exists(os.join_path(root, 'payload'))
	assert !os.exists(entry)
	assert db.get_pkg('removed') == none
}
