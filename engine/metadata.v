// derived from pacman lib/libalpm/be_local.c, be_sync.c and be_package.c,
// copyright (c) 2006-2025 pacman development team and (c) 2002-2006 judd vinet.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import strconv

struct MetadataLines {
	text string
mut:
	position int
}

// The view remains valid while the source text lives. Callers copy retained fields.
fn (mut input MetadataLines) next_view() ?string {
	if input.position == input.text.len { return none }
	rest := unsafe { input.text.substr_unsafe(input.position, input.text.len) }
	newline := rest.index_u8(`\n`)
	end := if newline < 0 { rest.len } else { newline }
	input.position += end + if newline < 0 { 0 } else { 1 }
	return metadata_line_view(unsafe { rest.substr_unsafe(0, end) })
}

fn metadata_line_view(line string) string {
	at := line.index_u8(0)
	return if at < 0 { line } else { unsafe { line.substr_unsafe(0, at) } }
}

// strtoofft accepts unsigned decimal only, then casts to signed off_t.
fn metadata_size(value string) i64 {
	if value == '' { return -1 }
	for c in value { if !c.is_digit() { return -1 } }
	number := strconv.parse_uint(value, 10, 64) or { return -1 }
	return i64(number)
}

fn metadata_date(value string) i64 {
	text := value.trim_left(' \t\r\u000b\u000c')
	if text == '' { return 0 }
	start := if text[0] == `+` || text[0] == `-` { 1 } else { 0 }
	if start == text.len { return 0 }
	digits := unsafe { text.substr_unsafe(start, text.len) }
	for c in digits { if !c.is_digit() { return 0 } }
	number := strconv.parse_uint(digits, 10, 64) or { return 0 }
	negative := text[0] == `-`
	limit := u64(9223372036854775807) + if negative { u64(1) } else { u64(0) }
	if number > limit { return 0 }
	if negative && number == u64(9223372036854775808) { return i64(-9223372036854775807) - 1 }
	return if negative { -i64(number) } else { i64(number) }
}

enum MetadataField {
	unknown
	name
	version
	filename
	base
	desc
	url
	arch
	builddate
	installdate
	packager
	reason
	size
	csize
	isize
	md5sum
	sha256sum
	pgpsig
	groups
	license
	validation
	depends
	optdepends
	makedepends
	checkdepends
	conflicts
	provides
	replaces
	files
	backup
	xdata
	data
}

const metadata_fields = {
	'%NAME%':         MetadataField.name
	'%VERSION%':      MetadataField.version
	'%FILENAME%':     MetadataField.filename
	'%BASE%':         MetadataField.base
	'%DESC%':         MetadataField.desc
	'%URL%':          MetadataField.url
	'%ARCH%':         MetadataField.arch
	'%BUILDDATE%':    MetadataField.builddate
	'%INSTALLDATE%':  MetadataField.installdate
	'%PACKAGER%':     MetadataField.packager
	'%REASON%':       MetadataField.reason
	'%SIZE%':         MetadataField.size
	'%CSIZE%':        MetadataField.csize
	'%ISIZE%':        MetadataField.isize
	'%MD5SUM%':       MetadataField.md5sum
	'%SHA256SUM%':    MetadataField.sha256sum
	'%PGPSIG%':       MetadataField.pgpsig
	'%GROUPS%':       MetadataField.groups
	'%LICENSE%':      MetadataField.license
	'%VALIDATION%':   MetadataField.validation
	'%DEPENDS%':      MetadataField.depends
	'%OPTDEPENDS%':   MetadataField.optdepends
	'%MAKEDEPENDS%':  MetadataField.makedepends
	'%CHECKDEPENDS%': MetadataField.checkdepends
	'%CONFLICTS%':    MetadataField.conflicts
	'%PROVIDES%':     MetadataField.provides
	'%REPLACES%':     MetadataField.replaces
	'%FILES%':        MetadataField.files
	'%BACKUP%':       MetadataField.backup
	'%XDATA%':        MetadataField.xdata
	'%DATA%':         MetadataField.data
}

fn metadata_field(origin PackageOrigin, key string) MetadataField {
	field := metadata_fields[key] or { return .unknown }
	match field {
		.installdate, .reason, .validation, .size, .xdata {
			if origin != .local_db { return .unknown }
		}
		.filename, .csize, .isize, .md5sum, .sha256sum, .pgpsig, .files, .data {
			if origin == .local_db { return .unknown }
		}
		.backup { return .unknown }
		else {}
	}
	return field
}

fn (field MetadataField) scalar() bool {
	return field in [.name, .version, .filename, .base, .desc, .url, .arch, .builddate, .installdate,
		.packager, .reason, .size, .csize, .isize, .md5sum, .sha256sum, .pgpsig]
}

fn append_metadata_dependencies(mut target []Dependency, values []string) {
	if values.len == 0 { return }
	// a database section supplies its size before conversion; avoid growing through discarded arrays.
	if target.len == 0 { target = []Dependency{cap: values.len} }
	for item in values { target << dep_from_string(item) }
}

fn (mut pkg Package) apply_metadata_scalar(field MetadataField, value string) ! {
	match field {
		.name {
			if value != pkg.name {
				pkg.diagnostics << 'name mismatch: ${value}'
				if pkg.origin == .local_db {
					pkg.local_metadata_log(.error, localized_message('%s database is inconsistent: name mismatch on package %s\n', 'local', pkg.name))
				} else if pkg.origin == .sync_db {
					pkg.sync_metadata_log(.error, localized_message('%s database is inconsistent: name mismatch on package %s\n', pkg.sync_database_name(), pkg.name))
				}
			}
		}
		.version {
			if value != pkg.version {
				pkg.diagnostics << 'version mismatch: ${value}'
				if pkg.origin == .local_db {
					pkg.local_metadata_log(.error, localized_message('%s database is inconsistent: version mismatch on package %s\n', 'local', pkg.name))
				} else if pkg.origin == .sync_db {
					pkg.sync_metadata_log(.error, localized_message('%s database is inconsistent: version mismatch on package %s\n', pkg.sync_database_name(), pkg.name))
				}
			}
		}
		.filename {
			if value.starts_with('.') || value.contains('/') || value.len > 4096 {
				if pkg.origin == .sync_db {
					message := if value.starts_with('.') || value.contains('/') {
						'%s database is inconsistent: filename of package %s is illegal\n'
					} else {
						'%s database is inconsistent: filename of package %s is too long\n'
					}
					pkg.sync_metadata_log(.error, localized_message(message, pkg.sync_database_name(), pkg.name))
				}
				return SyncFilenameError{ message: 'illegal package filename: ${value}' }
			}
			pkg.filename = value.clone()
			pkg.has_filename = true
		}
		.base {
			pkg.base = value.clone()
			pkg.has_base = true
		}
		.desc {
			pkg.desc = value.clone()
			pkg.has_desc = true
		}
		.url {
			pkg.url = value.clone()
			pkg.has_url = true
		}
		.arch {
			pkg.architecture = value.clone()
			pkg.has_architecture = true
		}
		.packager {
			pkg.packager = value.clone()
			pkg.has_packager = true
		}
		.builddate { pkg.build_date = metadata_date(value) }
		.installdate { pkg.install_date = metadata_date(value) }
		.size, .isize { pkg.isize = metadata_size(value) }
		.csize { pkg.size = metadata_size(value) }
		.reason {
			pkg.reason = match value {
				'0' { .explicit }
				'1' { .depend }
				else { .unknown }
			}
			if pkg.reason == .unknown {
				pkg.diagnostics << 'unknown install reason: ${value}'
				if pkg.origin == .local_db {
					pkg.local_metadata_log(.error, localized_message('unknown install reason for package %s: %s\n', pkg.name, value.clone()))
				}
			}
		}
		.sha256sum {
			pkg.sha256sum = value.clone()
			pkg.has_sha256sum = true
		}
		.pgpsig {
			pkg.base64_sig = value.clone()
			pkg.has_base64_sig = true
		}
		.md5sum {
			pkg.md5sum = value.clone()
			pkg.has_md5sum = true
		}
		else {}
	}
}

fn (mut pkg Package) append_xdata(item string) ! {
	at := item.index_u8(`=`)
	if at < 0 { return error('invalid extended package data: ${item}') }
	pkg.xdata << PackageXdata{item[..at], item[at + 1..]}
}

fn (mut pkg Package) apply_metadata_list(field MetadataField, values []string) ! {
	match field {
		.groups { pkg.groups << values }
		.license { pkg.licenses << values }
		.validation {
			for item in values {
				match item {
					'none' { pkg.validation |= 1 }
					// preserve verification history written by older package managers.
					'md5' { pkg.validation |= 2 }
					'sha256' { pkg.validation |= 4 }
					'pgp' { pkg.validation |= 8 }
					else {
						pkg.diagnostics << 'unknown validation type: ${item}'
						if pkg.origin == .local_db {
							pkg.local_metadata_log(.warning, localized_message('unknown validation type for package %s: %s\n', pkg.name, item))
						}
					}
				}
			}
		}
		.depends {
			append_metadata_dependencies(mut pkg.depends, values)
		}
		.optdepends {
			append_metadata_dependencies(mut pkg.optdepends, values)
		}
		.makedepends {
			append_metadata_dependencies(mut pkg.makedepends, values)
		}
		.checkdepends {
			append_metadata_dependencies(mut pkg.checkdepends, values)
		}
		.conflicts {
			append_metadata_dependencies(mut pkg.conflicts, values)
		}
		.provides {
			append_metadata_dependencies(mut pkg.provides, values)
		}
		.replaces {
			append_metadata_dependencies(mut pkg.replaces, values)
		}
		.files {
			pkg.files = []PackageFile{len: values.len}
			mut sorted := true
			for i, item in values {
				pkg.files[i] = PackageFile{ name: item }
				if sorted && i > 0 && item < values[i - 1] { sorted = false }
			}
			if !sorted { pkg.files.sort(a.name < b.name) }
		}
		.backup {
			for item in values {
				if at := item.index('\t') {
					pkg.backup << PackageBackup{item[..at], item[at + 1..], true}
				} else {
					pkg.backup << PackageBackup{ name: item }
				}
			}
		}
		.xdata, .data {
			for item in values { pkg.append_xdata(item)! }
		}
		else {}
	}
}

// scalar values consume exactly one line; list values stop at an empty line.
pub fn (mut pkg Package) parse_db_metadata(text string) ! {
	if pkg.origin == .local_db {
		mut input := LocalMetadataInput{ text: text }
		pkg.parse_local_description(mut input)!
		return
	}
	mut input := MetadataLines{ text: text }
	for {
		key := input.next_view() or { break }
		if key == '' { continue }
		field := metadata_field(pkg.origin, key)
		if field.scalar() {
			value := input.next_view() or { return error('missing value for ${key}') }
			pkg.apply_metadata_scalar(field, value)!
			continue
		}
		mut values := []string{}
		for {
			line := input.next_view() or {
				if pkg.origin == .sync_db {
					return error('unterminated metadata section ${key}')
				}
				break
			}
			if line == '' { break }
			if field != .unknown { values << line.clone() }
		}
		if field == .unknown {
			pkg.diagnostics << 'unknown metadata key: ${key}'
			continue
		}
		pkg.apply_metadata_list(field, values)!
	}
}

pub fn parse_pkginfo(text string) !Package {
	mut pkg := Package{ origin: .file, desc_loaded: true }
	pkg.parse_pkginfo_records(text)!
	problems := pkg.metadata_problems()
	if problems.len > 0 { return error(problems.join('; ')) }
	if !pkg.version.contains('-') { return error('package version has no release') }
	return pkg
}

fn (mut pkg Package) parse_pkginfo_records(text string) ! {
	mut input := MetadataLines{ text: text }
	mut number := 0
	mut name_seen := pkg.name != ''
	for {
		line := input.next_view() or { break }
		number++
		name_seen = pkg.parse_pkginfo_line(line, number, name_seen)!
	}
}

fn (mut pkg Package) parse_archive_pkginfo(mut reader ArchiveReader) ! {
	mut input := SyncMetadataInput{ reader: unsafe { &reader } }
	mut number := 0
	mut name_seen := pkg.name != ''
	for {
		more := input.next_view() or {
			pkg.local_metadata_log(.debug, 'error parsing package descfile\n')
			return err
		}
		if !more { break }
		number++
		name_seen = pkg.parse_pkginfo_line(input.value, number, name_seen)!
	}
}

fn (mut pkg Package) parse_pkginfo_line(line string, number int, name_seen bool) !bool {
	if line == '' || line.starts_with('#') { return name_seen }
	label := if name_seen { pkg.name } else { 'error' }
	at := line.index_u8(` `)
	if at < 0 || line.len - at < 3 || line[at + 1] != `=` || line[at + 2] != ` ` {
		pkg.diagnostics << 'invalid package description line'
		pkg.local_metadata_log(.debug, '${label}: syntax error in description file line ${number}\n')
		return name_seen
	}
	key := unsafe { line.substr_unsafe(0, at) }
	value := unsafe { line.substr_unsafe(at + 3, line.len) }
	match key {
		'pkgname' { pkg.name = value.clone() }
		'pkgver' { pkg.version = value.clone() }
		'basever' {}
		'backup' { pkg.backup << PackageBackup{ name: value.clone() } }
		'pkgbase' { pkg.apply_metadata_scalar(.base, value)! }
		'pkgdesc' { pkg.apply_metadata_scalar(.desc, value)! }
		'url' { pkg.apply_metadata_scalar(.url, value)! }
		'builddate' { pkg.apply_metadata_scalar(.builddate, value)! }
		'packager' { pkg.apply_metadata_scalar(.packager, value)! }
		'arch' { pkg.apply_metadata_scalar(.arch, value)! }
		'size' { pkg.apply_metadata_scalar(.isize, value)! }
		'group' { pkg.groups << value.clone() }
		'license' { pkg.licenses << value.clone() }
		'depend' { pkg.depends << dep_from_string(value) }
		'optdepend' { pkg.optdepends << dep_from_string(value) }
		'makedepend' { pkg.makedepends << dep_from_string(value) }
		'checkdepend' { pkg.checkdepends << dep_from_string(value) }
		'conflict' { pkg.conflicts << dep_from_string(value) }
		'replaces' { pkg.replaces << dep_from_string(value) }
		'provides' { pkg.provides << dep_from_string(value) }
		'xdata' { pkg.append_xdata(value)! }
		else {
			pkg.diagnostics << 'unknown package description key: ${key}'
			pkg.local_metadata_log(.warning, localized_message("%s: unknown key '%s' in package description\n", label, key.clone()))
			pkg.local_metadata_log(.debug, "${label}: unknown key '${key}' in description file line ${number}\n")
		}
	}
	return name_seen || key == 'pkgname'
}

fn (mut pkg Package) parse_local_files(text string) ! {
	mut input := LocalMetadataInput{ text: text }
	pkg.parse_local_file_records(mut input)!
}
