module nspkg

import nspkg.tests.signaturefixtures
import os

fn test_native_transaction_download_space_matches_c_on_real_tmpfs() ! {
	$if linux {
		base := os.join_path(os.temp_dir(), 'alpm-transaction-space-${os.getpid()}')
		os.mkdir_all(base)!
		defer { os.rmdir_all(base) or { eprintln(err) } }
		probe := os.join_path(base, 'probe')
		signaturefixtures.command('v', ['-path', os.dir(@VMODROOT) + '|@vlib|@vmodules', '-o',
			probe, os.join_path(@VMODROOT, 'tests', 'transaction_space_probe.v')])!
		output := signaturefixtures.command('timeout', ['30s', 'unshare', '--user', '--map-root-user',
			'--mount', probe, base, os.readlink('/proc/self/ns/mnt')!])!
		assert output.contains('native/C transaction download space verified')
	}
}
