// derived from pacman lib/libalpm/deps.c, copyright (c) 2006-2025
// pacman development team. SPDX-License-Identifier: GPL-2.0-or-later
module engine

pub enum Depmod {
	any = 1
	equal
	at_least
	at_most
	greater_than
	less_than
}

pub struct Dependency {
	storage           string
	version_start     int
	description_start int
pub:
	mod Depmod
}

pub fn dependency_from_fields(name string, version string, desc string, modifier Depmod, has_desc bool) Dependency {
	// one owned buffer retains all fields, each terminated for C consumers.
	version_start := name.len + 1
	description_start := version_start + version.len + 1
	size := description_start + desc.len + 1
	data := unsafe { malloc_noscan(size) }
	unsafe {
		if name.len > 0 { vmemcpy(data, name.str, name.len) }
		data[name.len] = 0
		if version.len > 0 { vmemcpy(data + version_start, version.str, version.len) }
		data[description_start - 1] = 0
		if desc.len > 0 { vmemcpy(data + description_start, desc.str, desc.len) }
		data[size - 1] = 0
	}
	return Dependency{
		storage:           unsafe { tos(data, size - 1) }
		version_start:     version_start
		// the sign distinguishes an absent description from a present empty one.
		description_start: if has_desc { description_start } else { -description_start }
		mod:               modifier
	}
}

@[inline]
pub fn (dep Dependency) name() string {
	if dep.version_start == 0 { return '' }
	return unsafe { tos(dep.storage.str, dep.version_start - 1) }
}

@[inline]
pub fn (dep Dependency) version() string {
	if dep.version_start == 0 { return '' }
	end := if dep.description_start < 0 { -dep.description_start } else { dep.description_start }
	return unsafe { tos(dep.storage.str + dep.version_start, end - dep.version_start - 1) }
}

@[inline]
pub fn (dep Dependency) desc() string {
	if dep.description_start == 0 { return '' }
	start := if dep.description_start < 0 { -dep.description_start } else { dep.description_start }
	return unsafe { tos(dep.storage.str + start, dep.storage.len - start) }
}

@[inline]
pub fn (dep Dependency) has_desc() bool {
	return dep.description_start > 0
}

pub fn (dep Dependency) clone() Dependency {
	return Dependency{ ...dep, storage: dep.storage.clone() }
}

pub fn dep_from_string(input string) Dependency {
	value := c_string_prefix(input)
	desc_at := value.index(': ') or { value.len }
	// only the returned fields need owned, NUL-terminated strings.
	spec := unsafe { value.substr_unsafe(0, desc_at) }
	mut at := spec.len
	mut width := 0
	mut modifier := Depmod.any
	// libalpm searches by operator priority, including on malformed input.
	if pos := spec.index('<') {
		at = pos
		width = if pos + 1 < spec.len && spec[pos + 1] == `=` { 2 } else { 1 }
		modifier = if width == 2 { .at_most } else { .less_than }
	} else if pos := spec.index('>') {
		at = pos
		width = if pos + 1 < spec.len && spec[pos + 1] == `=` { 2 } else { 1 }
		modifier = if width == 2 { .at_least } else { .greater_than }
	} else if pos := spec.index('=') {
		at = pos
		width = 1
		modifier = .equal
	}
	name := unsafe { spec.substr_unsafe(0, at) }
	version := unsafe { spec.substr_unsafe(at + width, spec.len) }
	desc := if desc_at < value.len {
		unsafe { value.substr_unsafe(desc_at + 2, value.len) }
	} else {
		''
	}
	return dependency_from_fields(name, version, desc, modifier, desc_at < value.len)
}

pub fn (dep Dependency) compute_string() string {
	op := match dep.mod {
		.any { '' }
		.equal { '=' }
		.at_least { '>=' }
		.at_most { '<=' }
		.greater_than { '>' }
		.less_than { '<' }
	}
	version := if dep.mod == .any { '' } else { dep.version() }
	desc := if dep.has_desc() { ': ' + dep.desc() } else { '' }
	return dep.name() + op + version + desc
}
