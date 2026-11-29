module nspkg

import nspkg.tests.signaturefixtures
import os

fn test_native_removal_keeps_mountpoints_and_reports_readonly_filesystems() ! {
	$if linux {
		base := os.join_path(os.temp_dir(), 'alpm-remove-mounts-${os.getpid()}')
		os.mkdir_all(base)!
		defer { os.rmdir_all(base) or { eprintln(err) } }
		probe := os.join_path(base, 'probe')
		signaturefixtures.command('v', ['-o', probe,
			os.join_path(@VMODROOT, 'tests', 'removal_mount_probe.v')])!
		output := signaturefixtures.command('timeout', ['20s', 'unshare', '--user', '--map-root-user',
			'--mount', probe, base, os.readlink('/proc/self/ns/mnt')!])!
		assert output.contains('native mountpoint and read-only removal verified')
	}
}
