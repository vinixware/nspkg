module coracle

import nspkg.engine
import nspkg.tests.archivefixtures
import os

fn local_write_fixture(base string, description string) ! {
	entry := os.join_path(base, 'local', 'app-1-1')
	os.mkdir_all(entry)!
	os.write_file(os.join_path(base, 'local', 'ALPM_DB_VERSION'), '9\n')!
	os.write_file(os.join_path(entry, 'desc'), description)!
	os.write_file(os.join_path(entry, 'files'), 'files stay untouched\n')!
}

fn local_reference_install(old &Handle, path string) ! {
	pkg := old.pkg_load(path, 1, 0)!
	old.trans_init(.db_only | .no_deps | .no_hooks | .no_scriptlet)!
	defer { old.trans_release() or { eprintln(err) } }
	old.add_pkg(pkg)!
	prepared := old.trans_prepare()!
	prepared.free()
	result := old.trans_commit()!
	result.free()
}

fn test_native_install_reason_writes_match_libalpm() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-local-reason-parity-${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	for fields in 0 .. 32 {
		mut text := '%NAME%\napp\n\n%VERSION%\n1-1\n\n%REASON%\n0\n\n'
		for index, key in ['BASE', 'DESC', 'URL', 'ARCH', 'PACKAGER'] {
			if fields & (1 << index) != 0 {
				text += '%${key}%\n${if fields % 3 == 0 { '' } else { 'value with spaces  ' }}\n\n'
			}
		}
		text += '%BUILDDATE%\n-1\n\n%INSTALLDATE%\n1700000000\n\n%SIZE%\n42\n\n%GROUPS%\nz\na\nz\n\n%LICENSE%\nMIT\nGPL\n\n%VALIDATION%\npgp\nsha256\nnone\n\n%DEPENDS%\nbase>=2:1\n\n%OPTDEPENDS%\nviewer: helps\n\n%MAKEDEPENDS%\ncompiler\n\n%CHECKDEPENDS%\nrunner\n\n%PROVIDES%\nvirtual=1\n\n%CONFLICTS%\nold<2\n\n%REPLACES%\nold\n\n%XDATA%\npkgtype=pkg\ncustom=a=b\n\n'
		old_base := os.join_path(dir, '${fields}-old')
		base := os.join_path(dir, '${fields}-native')
		local_write_fixture(old_base, text)!
		local_write_fixture(base, text)!
		old := initialize('/', old_base)!
		defer { old.release() or { eprintln(err) } }
		mut native := engine.initialize('/', base)!
		defer { native.release() or { eprintln(err) } }
		old_db := old.get_localdb()!
		mut db := native.local_database()!
		pkg := old_db.get_pkg('app') or { return error('missing C package') }
		mut actual := db.get_pkg('app') or { return error('missing native package') }
		for reason in [0, 1, 2] {
			pkg.set_reason(unsafe { PackageReason(reason) })!
			actual.set_reason(unsafe { engine.InstallReason(reason) })!
			assert u32(actual.reason) == u32(pkg.get_reason())
			assert os.read_file(os.join_path(base, 'local', 'app-1-1', 'desc'))! == os.read_file(os.join_path(old_base, 'local', 'app-1-1', 'desc'))!, '${fields}/${reason}'
			assert os.read_file(os.join_path(base, 'local', 'app-1-1', 'files'))! == 'files stay untouched\n'
		}
	}
}

fn test_native_local_desc_and_files_match_c_database_only_installs() ! {
	dir := os.join_path(os.vtmp_dir(), 'alpm-local-record-parity-${os.getpid()}')
	root := os.join_path(dir, 'root')
	archives := os.join_path(dir, 'archives')
	dbpath := os.join_path(dir, 'db')
	for path in [root, archives, dbpath] { os.mkdir_all(path)! }
	defer { os.rmdir_all(dir) or { eprintln(err) } }
	old := initialize(root, dbpath)!
	defer { old.release() or { eprintln(err) } }
	for index in 0 .. 8 {
		name := 'fixture${index}'
		mut info := 'pkgname = ${name}\npkgver = 1:2-3\nxdata = pkgtype=pkg\nxdata = custom=a=b\n'
		if index != 0 {
			for key in ['pkgbase', 'pkgdesc', 'url', 'arch', 'packager'] {
				info += '${key} = ${if index == 1 {
					''
				} else if key == 'arch' {
					'any'
				} else {
					'text'
				}}\n'
			}
			info += 'builddate = 1700000000\nsize = 42\ngroup = z\ngroup = a\nlicense = MIT\nlicense = GPL\ndepend = base>=2\noptdepend = tool: helps\nmakedepend = compiler\ncheckdepend = runner\nreplaces = old\nconflict = old<2\nprovides = virtual=1\n'
		}
		if index % 2 == 0 { info += 'backup = etc/app.conf\n' }
		path := os.join_path(archives, '${name}.pkg.tar')
		mut entries := [archivefixtures.Entry{ name: '.PKGINFO', text: info }]
		if index != 3 {
			entries << [archivefixtures.Entry{ name: 'etc/', directory: true },
				archivefixtures.Entry{ name: 'etc/app.conf', text: 'config' },
				archivefixtures.Entry{ name: 'usr/', directory: true },
				archivefixtures.Entry{ name: 'usr/app', text: 'app' }]
		}
		archivefixtures.write(path, entries, index % 2 == 0)!
		local_reference_install(old, path)!
		assert !os.exists(os.join_path(root, 'etc', 'app.conf'))
	}
	mut process := os.new_process('v')
	process.set_args([os.join_path(@VMODROOT, 'engine', 'local_storage_test.v')])
	mut environment := os.environ()
	environment['ALPM_LOCAL_WRITE_REFERENCE'] = os.join_path(dbpath, 'local')
	environment['ALPM_LOCAL_WRITE_ARCHIVES'] = archives
	process.set_environment(environment)
	process.set_redirect_stdio()
	process.run()
	defer { process.close() }
	output := process.stdout_slurp()
	diagnostic := process.stderr_slurp()
	process.wait()
	assert process.code == 0, '${diagnostic}\n${output}'
	assert output.contains('native local writer matched 8 C records')
}
