module coracle

import json2
import os

struct KeyTransportObservation {
	success   bool
	known     bool
	questions []string
	detail    string
	scenario  string
	requests  [][]string
	log       string
	backend   string
	code      int
	tls_names []string
	actions   []string
}

fn key_transport_command(tool string, args []string) !string {
	mut process := os.new_process(tool)
	process.set_args(args)
	process.set_redirect_stdio()
	process.run()
	defer { process.close() }
	output := process.stdout_slurp()
	diagnostic := process.stderr_slurp()
	process.wait()
	if process.code != 0 { return error('${tool} failed ${process.code}: ${diagnostic}') }
	return output
}

fn key_transport_request_order(requests [][]string) [][]string {
	mut foreground := [][]string{}
	mut policies := [][]string{}
	// GnuPG's policy request can overlap fallback HKP; preserve its bytes and count.
	for request in requests {
		if request[0] == 'https' && request[1].ends_with('/policy') {
			policies << request
		} else {
			foreground << request
		}
	}
	foreground << policies
	return foreground
}

fn test_native_keyserver_and_wkd_transport_with_real_gnupg() ! {
	$if linux {
		dir := os.join_path(os.temp_dir(), 'alpm-key-transport-${os.getpid()}')
		os.mkdir_all(dir)!
		defer {
			// gnupg agents can outlive a timed-out fixture; reap them before removing homes.
			for name in os.ls(dir) or {
				eprintln(err)
				[]string{}
			} {
				home := os.join_path(dir, name)
				if os.exists(os.join_path(home, 'gpg.conf')) {
					key_transport_command('gpgconf', ['--homedir', home, '--kill', 'all']) or { eprintln(err) }
				}
			}
			os.rmdir_all(dir) or { eprintln(err) }
		}
		probe := os.join_path(dir, 'probe')
		fixture := os.join_path(dir, 'fixture')
		hosts := os.read_file('/etc/hosts')!
		bundle := compute_sha256sum('/etc/ssl/cert.pem') or { return error('cannot read system CA bundle') }
		key_transport_command('v', ['-path', os.dir(@VMODROOT) + '|@vlib|@vmodules', '-o', probe,
			os.join_path(@VMODROOT, 'tests', 'key_transport_probe.v')])!
		key_transport_command('v', ['-path', os.dir(@VMODROOT) + '|@vlib|@vmodules', '-o', fixture,
			os.join_path(@VMODROOT, 'tests', 'key_transport_fixture.v')])!
		result := key_transport_command('timeout', ['120s', 'unshare', '--user', '--map-root-user',
			'--net', '--mount', fixture, probe, dir, '--parent-mount',
			os.readlink('/proc/self/ns/mnt')!, '--parent-net', os.readlink('/proc/self/ns/net')!])!
		observations := json2.decode[[]KeyTransportObservation](result)!
		assert observations.len == 44
		assert os.read_file('/etc/hosts')! == hosts
		assert compute_sha256sum('/etc/ssl/cert.pem') or { '' } == bundle
		mut reference := map[string]KeyTransportObservation{}
		mut mismatches := []string{}
		mut comparisons, code_guards := 0, 0
		for observation in observations {
			expected := observation.scenario !in ['missing', 'declined', 'index-mismatch',
				'body-mismatch', 'wkd-untrusted', 'load-missing', 'load-declined', 'load-mismatch',
				'db-wkd-untrusted', 'db-declined']
			assert observation.success == expected, '${observation.scenario}: ${observation.detail}\n${observation.requests}\n${observation.log}'
			assert observation.known == expected
			assert observation.questions.len == 1
			if observation.scenario == 'declined' {
				assert observation.requests.len == 0
			}
			if observation.scenario == 'wkd' {
				assert observation.requests.len > 0 && observation.requests.all(it[0] == 'https'), '${observation.requests}\n${observation.log}'
			}
			if observation.scenario == 'wkd-untrusted' {
				assert observation.tls_names.len > 0 && observation.tls_names.all(it in [
					'openpgpkey.fixture.test',
					'fixture.test',
				])
				assert observation.requests.all(it[0] == 'http')
			}
			if observation.scenario in ['wkd-fallback', 'wkd-wrong'] {
				assert observation.requests[0][0] == 'https', '${observation.scenario}: ${observation.requests}'
				assert observation.requests.any(it[0] == 'http'), '${observation.scenario}: ${observation.requests}\n${observation.log}'
			}
			if observation.scenario == 'index-mismatch' {
				assert observation.requests.len == 1
			}
			if observation.scenario == 'hkp-short' {
				indexes := observation.requests.filter(it[1].contains('op=index'))
				assert indexes.len == 2
				assert indexes[0][1].all_after('search=0x').len == 40
				assert indexes[1][1].all_after('search=0x').len == 8
			}
			if observation.backend == 'reference' { reference[observation.scenario] = observation }
			if observation.backend in ['native', 'public'] {
				comparisons++
				old := reference[observation.scenario]
				// be_package.c's missing-key prepass returns without setting pm_errno.
				assert observation.code == if expected {
					0
				} else if observation.scenario.starts_with('db-') {
					int(Errno.db_invalid_sig)
				} else {
					int(Errno.pkg_invalid_sig)
				}, observation.scenario
				assert observation.questions == old.questions, observation.scenario
				assert key_transport_request_order(observation.requests) == key_transport_request_order(old.requests), '${observation.scenario}: ${observation.requests} != ${old.requests}'
				if observation.scenario in ['load-missing', 'load-declined', 'load-mismatch'] {
					// cold init observes the absent trustdb; the C prepass leaves that stale errno.
					code_guards++
					assert old.code == int(Errno.not_a_file) && old.detail == Errno.not_a_file.strerror()
					assert observation.code == int(Errno.pkg_invalid_sig)
				} else {
					assert observation.code == old.code, '${observation.scenario}: ${observation.code} != ${old.code}'
				}
				if observation.actions != old.actions {
					mismatches << '${observation.scenario}:\n${observation.actions}\n!=\n${old.actions}'
				}
			}
		}
		assert mismatches.len == 0, mismatches.join('\n')
		assert comparisons == 22 && code_guards == 6
	}
}
