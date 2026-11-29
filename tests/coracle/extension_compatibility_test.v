module coracle

import nspkg.tests.signaturefixtures
import nspkg.tests.hookfixtures
import os

fn test_native_hooks_scriptlets_and_ldconfig_match_libalpm() ! {
	$if linux {
		base := os.join_path(os.temp_dir(), 'alpm-extension-parity-${os.getpid()}')
		os.mkdir_all(base)!
		defer {
			hookfixtures.cleanup_long_paths(base) or { eprintln(err) }
			os.rmdir_all(base) or { eprintln(err) }
		}
		probe := os.join_path(base, 'probe')
		signaturefixtures.command('v', ['-path', os.dir(@VMODROOT) + '|@vlib|@vmodules', '-o',
			probe, os.join_path(@VMODROOT, 'tests', 'extension_probe.v')])!
		output := signaturefixtures.command('timeout', ['120s', 'unshare', '--user', '--map-root-user',
			'--mount', probe, base, os.readlink('/proc/self/ns/mnt')!])!
		assert output.contains('85 core and 85 public/libalpm extension transactions verified')
	}
}
