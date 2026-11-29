// fixtures from pacman test/util/vercmptest.sh. GPL-2.0-or-later
module engine

import v.vmod

fn test_engine_version_matches_manifest_by_default() ! {
	$if !nspkg_engine_version ? {
		manifest := vmod.decode(@VMOD_FILE)!
		assert engine_version == manifest.version
	}
}

fn test_pacman_version_vectors() {
	assert pkg_vercmp('1.5.0', '1.5.0') == 0
	assert pkg_vercmp('1.5.0', '1.5.0') == 0
	assert pkg_vercmp('1.5.1', '1.5.0') == 1
	assert pkg_vercmp('1.5.0', '1.5.1') == -1
	assert pkg_vercmp('1.5.1', '1.5') == 1
	assert pkg_vercmp('1.5', '1.5.1') == -1
	assert pkg_vercmp('1.5.0-1', '1.5.0-1') == 0
	assert pkg_vercmp('1.5.0-1', '1.5.0-1') == 0
	assert pkg_vercmp('1.5.0-1', '1.5.0-2') == -1
	assert pkg_vercmp('1.5.0-2', '1.5.0-1') == 1
	assert pkg_vercmp('1.5.0-1', '1.5.1-1') == -1
	assert pkg_vercmp('1.5.1-1', '1.5.0-1') == 1
	assert pkg_vercmp('1.5.0-2', '1.5.1-1') == -1
	assert pkg_vercmp('1.5.1-1', '1.5.0-2') == 1
	assert pkg_vercmp('1.5-1', '1.5.1-1') == -1
	assert pkg_vercmp('1.5.1-1', '1.5-1') == 1
	assert pkg_vercmp('1.5-2', '1.5.1-1') == -1
	assert pkg_vercmp('1.5.1-1', '1.5-2') == 1
	assert pkg_vercmp('1.5-2', '1.5.1-2') == -1
	assert pkg_vercmp('1.5.1-2', '1.5-2') == 1
	assert pkg_vercmp('1.5', '1.5-1') == 0
	assert pkg_vercmp('1.5-1', '1.5') == 0
	assert pkg_vercmp('1.5-1', '1.5') == 0
	assert pkg_vercmp('1.5', '1.5-1') == 0
	assert pkg_vercmp('1.1-1', '1.1') == 0
	assert pkg_vercmp('1.1', '1.1-1') == 0
	assert pkg_vercmp('1.0-1', '1.1') == -1
	assert pkg_vercmp('1.1', '1.0-1') == 1
	assert pkg_vercmp('1.1-1', '1.0') == 1
	assert pkg_vercmp('1.0', '1.1-1') == -1
	assert pkg_vercmp('1.5b-1', '1.5-1') == -1
	assert pkg_vercmp('1.5-1', '1.5b-1') == 1
	assert pkg_vercmp('1.5b', '1.5') == -1
	assert pkg_vercmp('1.5', '1.5b') == 1
	assert pkg_vercmp('1.5b-1', '1.5') == -1
	assert pkg_vercmp('1.5', '1.5b-1') == 1
	assert pkg_vercmp('1.5b', '1.5.1') == -1
	assert pkg_vercmp('1.5.1', '1.5b') == 1
	assert pkg_vercmp('1.0a', '1.0alpha') == -1
	assert pkg_vercmp('1.0alpha', '1.0a') == 1
	assert pkg_vercmp('1.0alpha', '1.0b') == -1
	assert pkg_vercmp('1.0b', '1.0alpha') == 1
	assert pkg_vercmp('1.0b', '1.0beta') == -1
	assert pkg_vercmp('1.0beta', '1.0b') == 1
	assert pkg_vercmp('1.0beta', '1.0rc') == -1
	assert pkg_vercmp('1.0rc', '1.0beta') == 1
	assert pkg_vercmp('1.0rc', '1.0') == -1
	assert pkg_vercmp('1.0', '1.0rc') == 1
	assert pkg_vercmp('1.5.a', '1.5') == 1
	assert pkg_vercmp('1.5', '1.5.a') == -1
	assert pkg_vercmp('1.5.b', '1.5.a') == 1
	assert pkg_vercmp('1.5.a', '1.5.b') == -1
	assert pkg_vercmp('1.5.1', '1.5.b') == 1
	assert pkg_vercmp('1.5.b', '1.5.1') == -1
	assert pkg_vercmp('1.5.b-1', '1.5.b') == 0
	assert pkg_vercmp('1.5.b', '1.5.b-1') == 0
	assert pkg_vercmp('1.5-1', '1.5.b') == -1
	assert pkg_vercmp('1.5.b', '1.5-1') == 1
	assert pkg_vercmp('2.0', '2_0') == 0
	assert pkg_vercmp('2_0', '2.0') == 0
	assert pkg_vercmp('2.0_a', '2_0.a') == 0
	assert pkg_vercmp('2_0.a', '2.0_a') == 0
	assert pkg_vercmp('2.0a', '2.0.a') == -1
	assert pkg_vercmp('2.0.a', '2.0a') == 1
	assert pkg_vercmp('2___a', '2_a') == 1
	assert pkg_vercmp('2_a', '2___a') == -1
	assert pkg_vercmp('0:1.0', '0:1.0') == 0
	assert pkg_vercmp('0:1.0', '0:1.0') == 0
	assert pkg_vercmp('0:1.0', '0:1.1') == -1
	assert pkg_vercmp('0:1.1', '0:1.0') == 1
	assert pkg_vercmp('1:1.0', '0:1.0') == 1
	assert pkg_vercmp('0:1.0', '1:1.0') == -1
	assert pkg_vercmp('1:1.0', '0:1.1') == 1
	assert pkg_vercmp('0:1.1', '1:1.0') == -1
	assert pkg_vercmp('1:1.0', '2:1.1') == -1
	assert pkg_vercmp('2:1.1', '1:1.0') == 1
	assert pkg_vercmp('1:1.0', '0:1.0-1') == 1
	assert pkg_vercmp('0:1.0-1', '1:1.0') == -1
	assert pkg_vercmp('1:1.0-1', '0:1.1-1') == 1
	assert pkg_vercmp('0:1.1-1', '1:1.0-1') == -1
	assert pkg_vercmp('0:1.0', '1.0') == 0
	assert pkg_vercmp('1.0', '0:1.0') == 0
	assert pkg_vercmp('0:1.0', '1.1') == -1
	assert pkg_vercmp('1.1', '0:1.0') == 1
	assert pkg_vercmp('0:1.1', '1.0') == 1
	assert pkg_vercmp('1.0', '0:1.1') == -1
	assert pkg_vercmp('1:1.0', '1.0') == 1
	assert pkg_vercmp('1.0', '1:1.0') == -1
	assert pkg_vercmp('1:1.0', '1.1') == 1
	assert pkg_vercmp('1.1', '1:1.0') == -1
	assert pkg_vercmp('1:1.1', '1.1') == 1
	assert pkg_vercmp('1.1', '1:1.1') == -1
}

fn test_large_numeric_segments() {
	assert pkg_vercmp('99999999999999999999999999999999999999', '10000000000000000000000000000000000000') == 1
	assert pkg_vercmp('00000000000000000000000000000000000001', '1') == 0
}

fn test_c_string_boundaries() {
	assert pkg_vercmp('1.0\x002.0', '1.0') == 0
	assert pkg_vercmp('\x00', '') == 0
}
