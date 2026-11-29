module coracle

import nspkg.tests.signaturefixtures
import os

fn C.geteuid() u32

fn test_extraction_metadata_warnings_match_libalpm() ! {
	$if !linux {
		return
	}
	base := os.join_path(os.vtmp_dir(), 'alpm-extraction-metadata-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	probe := os.join_path(base, 'probe')
	signaturefixtures.command('v', ['-path', os.dir(@VMODROOT) + '|@vlib|@vmodules', '-o', probe,
		os.join_path(@VMODROOT, 'tests/extraction_metadata_probe.v')])!
	rooted := os.join_path(base, 'namespace')
	os.mkdir(rooted)!
	output := signaturefixtures.command('timeout', ['90s', 'unshare', '--user', '--map-root-user',
		'--mount', probe, rooted, os.readlink('/proc/self/ns/mnt')!])!
	assert output.contains('96 extraction metadata comparisons verified')
	assert output.contains('native metadata failure and inode guards verified')
	if C.geteuid() != 0 {
		ordinary := os.join_path(base, 'ordinary')
		os.mkdir(ordinary)!
		result := signaturefixtures.command('timeout', ['90s', probe, ordinary, 'ordinary-user'])!
		assert result.contains('96 extraction metadata comparisons verified')
		assert result.contains('native metadata failure and inode guards verified')
	}
}
