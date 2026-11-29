module transactionfixtures

import nspkg.tests.archivefixtures
import crypto.sha256
import os

pub struct Fixture {
pub:
	base    string
	root    string
	db      string
	cache   string
	server  string
	names   []string
	entries []archivefixtures.Entry
}

pub fn create(base string, scenario string) !Fixture {
	root := os.join_path(base, 'root')
	db := os.join_path(base, 'db')
	cache := os.join_path(base, 'cache')
	server := os.join_path(base, 'server')
	for path in [root, cache, server, os.join_path(db, 'sync'), os.join_path(db, 'local', 'app-1-1')] {
		os.mkdir_all(path)!
	}
	os.write_file(os.join_path(db, 'local', 'ALPM_DB_VERSION'), '9\n')!
	os.write_file(os.join_path(db, 'local', 'app-1-1', 'desc'), '%REASON%\n1\n\n')!
	os.write_file(os.join_path(db, 'local', 'app-1-1', 'files'), '%FILES%\nold-payload\n\n')!
	os.write_file(os.join_path(root, 'old-payload'), 'old')!
	mut names := ['app']
	if scenario in ['multiple', 'mixed'] { names << 'second' }
	mut entries := []archivefixtures.Entry{}
	for name in names {
		filename := '${name}-2-1.pkg.tar'
		path := os.join_path(server, filename)
		actual_name := if scenario == 'metadata-name' { 'wrong' } else { name }
		actual_version := if scenario == 'metadata-version' { '3-1' } else { '2-1' }
		actual_size := if scenario == 'metadata-size' { 7 } else { 6 }
		pkginfo := 'pkgname = ${actual_name}\npkgver = ${actual_version}\nsize = ${actual_size}\npackager = Fixture <fixture@example.invalid>\ndepend = virtual>=1: archive description\ndepend = second-dep\nconflict = old-name\nreplaces = obsolete\nprovides = capability=2\ngroup = alpha\ngroup = beta\n'
		archivefixtures.write(path, [
			archivefixtures.Entry{ name: '.PKGINFO', text: pkginfo },
			archivefixtures.Entry{ name: 'usr/', directory: true },
			archivefixtures.Entry{ name: 'usr/bin/', directory: true },
			archivefixtures.Entry{ name: 'usr/bin/${name}', text: 'binary' },
		], false)!
		if scenario == 'invalid-archive' { os.write_file(path, 'not a package')! }
		hash := sha256.sum(os.read_bytes(path)!).hex()
		info := os.stat(path)!
		mut fields := '%FILENAME%\n${filename}\n\n%NAME%\n${name}\n\n%VERSION%\n2-1\n\n%CSIZE%\n${info.size}\n\n%ISIZE%\n6\n\n%PACKAGER%\nFixture <fixture@example.invalid>\n\n'
		if scenario != 'missing-checksum' {
			fields += '%SHA256SUM%\n${if scenario == 'bad-checksum' { '0'.repeat(64) } else { hash }}\n\n'
		}
		depends := if scenario == 'metadata-depends' {
			['different']
		} else if scenario == 'metadata-order' {
			['second-dep', 'virtual>=1: repository description']
		} else {
			['virtual>=1: repository description', 'second-dep']
		}
		fields += '%DEPENDS%\n${depends.join('\n')}\n\n'
		for pair in [['CONFLICTS', 'old-name'], ['REPLACES', 'obsolete'], ['PROVIDES', 'capability=2']] {
			value := if scenario == 'metadata-' + pair[0].to_lower() {
				'different'
			} else {
				pair[1]
			}
			fields += '%${pair[0]}%\n${value}\n\n'
		}
		groups := if scenario == 'metadata-groups' {
			['other']
		} else if scenario == 'metadata-duplicate' {
			['alpha', 'alpha']
		} else if scenario == 'metadata-order' {
			['beta', 'alpha']
		} else {
			['alpha', 'beta']
		}
		fields += '%GROUPS%\n${groups.join('\n')}\n\n'
		entries << archivefixtures.Entry{ name: '${name}-2-1/desc', text: fields }
		if scenario !in ['fetch', 'partial', 'cache-server', 'fallback', 'missing-package'] {
			os.cp(path, os.join_path(cache, filename))!
		}
		if scenario == 'partial' {
			os.write_file_array(os.join_path(cache, filename + '.part'), os.read_bytes(path)![..100])!
		}
		if scenario == 'missing-package' { os.rm(path)! }
	}
	fixture := Fixture{ base: base, root: root, db: db, cache: cache, server: server, names: names, entries: entries }
	write_database(fixture, '')!
	return fixture
}

pub fn write_database(fixture Fixture, extra string) ! {
	entries := fixture.entries.map(archivefixtures.Entry{ ...it, text: it.text + extra })
	archivefixtures.write(os.join_path(fixture.db, 'sync', 'core.db'), entries, false)!
}

pub fn servers(fixture Fixture, scenario string) []string {
	return match scenario {
		'no-server' { []string{} }
		'cache-server' { ['file://' + fixture.server + '/absent'] }
		'fallback' { ['file://' + fixture.server + '/absent', 'file://' + fixture.server] }
		else { ['file://' + fixture.server] }
	}
}
