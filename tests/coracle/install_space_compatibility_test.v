module coracle

import nspkg.tests.signaturefixtures
import os

fn test_native_installation_diskspace_matches_source_on_real_mounts() ! {
	$if linux {
		base := os.join_path(os.temp_dir(), 'alpm-install-space-${os.getpid()}')
		os.mkdir_all(base)!
		defer { os.rmdir_all(base) or { eprintln(err) } }
		probe := os.join_path(base, 'probe')
		signaturefixtures.command('v', ['-path', os.dir(@VMODROOT) + '|@vlib|@vmodules', '-o',
			probe, os.join_path(@VMODROOT, 'tests', 'install_space_probe.v')])!
		output := signaturefixtures.command('timeout', ['45s', 'unshare', '--user', '--map-root-user',
			'--mount', probe, base, os.readlink('/proc/self/ns/mnt')!])!
		assert output.contains('16 native/libalpm installation space comparisons verified')
	}
}
