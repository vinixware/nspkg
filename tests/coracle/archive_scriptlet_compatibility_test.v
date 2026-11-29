module coracle

import nspkg.tests.signaturefixtures
import os

fn test_archive_scriptlet_staging_matches_libalpm() ! {
	$if !linux {
		return
	}
	base := os.join_path(os.vtmp_dir(), 'alpm-archive-scriptlet-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	probe := os.join_path(base, 'probe')
	signaturefixtures.command('v', ['-path', os.dir(@VMODROOT) + '|@vlib|@vmodules', '-o', probe,
		os.join_path(@VMODROOT, 'tests', 'archive_scriptlet_probe.v')])!
	output := signaturefixtures.command('timeout', ['60s', 'unshare', '--user', '--map-root-user',
		'--mount', probe, base, os.readlink('/proc/self/ns/mnt')!])!
	assert output.contains('48 archive scriptlet comparisons verified')
}
