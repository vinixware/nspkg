module nspkg

import nspkg.tests.signaturefixtures
import os

fn test_native_file_preflight_handles_cyclic_directory_mounts() ! {
	$if linux {
		base := os.join_path(os.temp_dir(), 'alpm-file-conflict-mounts-${os.getpid()}')
		os.mkdir_all(base)!
		defer { os.rmdir_all(base) or { eprintln(err) } }
		probe := os.join_path(base, 'probe')
		signaturefixtures.command('v', ['-o', probe,
			os.join_path(@VMODROOT, 'tests', 'file_conflict_mount_probe.v')])!
		dependencies := signaturefixtures.command('ldd', [probe])!
		assert !dependencies.contains('libalpm')
		output := signaturefixtures.command('timeout', ['20s', 'unshare', '--user', '--map-root-user',
			'--mount', probe, base, os.readlink('/proc/self/ns/mnt')!])!
		assert output.contains('native file preflight rejects cyclic bind mounts without mutation')
	}
}
