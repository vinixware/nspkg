// section order and omission rules follow pacman be_local.c's db writer.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import strings

fn local_scalar(mut out strings.Builder, key string, value string) {
	out.write_string('%${key}%\n${c_string_prefix(value)}\n\n')
}

fn local_list(mut out strings.Builder, key string, values []string) {
	if values.len == 0 { return }
	out.write_string('%${key}%\n')
	for value in values {
		out.write_string(c_string_prefix(value))
		out.write_u8(`\n`)
	}
	out.write_string('\n')
}

fn (pkg &Package) local_description() string {
	mut out := strings.new_builder(512)
	local_scalar(mut out, 'NAME', pkg.name)
	local_scalar(mut out, 'VERSION', pkg.version)
	if pkg.has_base || pkg.base != '' { local_scalar(mut out, 'BASE', pkg.base) }
	if pkg.has_desc || pkg.desc != '' { local_scalar(mut out, 'DESC', pkg.desc) }
	if pkg.has_url || pkg.url != '' { local_scalar(mut out, 'URL', pkg.url) }
	if pkg.has_architecture || pkg.architecture != '' {
		local_scalar(mut out, 'ARCH', pkg.architecture)
	}
	if pkg.build_date != 0 { local_scalar(mut out, 'BUILDDATE', pkg.build_date.str()) }
	if pkg.install_date != 0 { local_scalar(mut out, 'INSTALLDATE', pkg.install_date.str()) }
	if pkg.has_packager || pkg.packager != '' { local_scalar(mut out, 'PACKAGER', pkg.packager) }
	if pkg.isize != 0 { local_scalar(mut out, 'SIZE', pkg.isize.str()) }
	if pkg.reason != .explicit { local_scalar(mut out, 'REASON', u32(pkg.reason).str()) }
	local_list(mut out, 'GROUPS', pkg.groups)
	local_list(mut out, 'LICENSE', pkg.licenses)
	if pkg.validation != 0 {
		out.write_string('%VALIDATION%\n')
		if pkg.validation & 1 != 0 { out.write_string('none\n') }
		if pkg.validation & 2 != 0 { out.write_string('md5\n') }
		if pkg.validation & 4 != 0 { out.write_string('sha256\n') }
		if pkg.validation & 8 != 0 { out.write_string('pgp\n') }
		out.write_string('\n')
	}
	local_list(mut out, 'REPLACES', pkg.replaces.map(it.compute_string()))
	local_list(mut out, 'DEPENDS', pkg.depends.map(it.compute_string()))
	local_list(mut out, 'OPTDEPENDS', pkg.optdepends.map(it.compute_string()))
	local_list(mut out, 'CONFLICTS', pkg.conflicts.map(it.compute_string()))
	local_list(mut out, 'PROVIDES', pkg.provides.map(it.compute_string()))
	local_list(mut out, 'XDATA', pkg.xdata.map('${it.name}=${it.value}'))
	return out.str()
}

fn (pkg &Package) local_files() string {
	mut out := strings.new_builder(256)
	if pkg.files.len > 0 {
		out.write_string('%FILES%\n')
		for file in pkg.files {
			out.write_string(c_string_prefix(file.name))
			out.write_u8(`\n`)
		}
		out.write_u8(`\n`)
	}
	// db-only installs have no computed hash; libc prints the absent pointer this way.
	local_list(mut out, 'BACKUP', pkg.backup.map('${it.name}\t${if it.has_hash || it.hash != '' {
		it.hash
	} else {
		'(null)'
	}}'))
	return out.str()
}
