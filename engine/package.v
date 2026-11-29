// behavior referenced to pacman lib/libalpm/package.c and deps.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

pub enum PackageOrigin {
	file = 1
	local_db
	sync_db
}

pub enum InstallReason {
	explicit
	depend
	unknown
}

pub struct PackageFile {
pub:
	name string
	size i64
	mode u32
}

pub struct PackageBackup {
pub:
	name     string
	hash     string
	has_hash bool
}

pub struct PackageXdata {
pub:
	name  string
	value string
}

pub struct Package {
pub mut:
	name             string
	version          string
	base             string
	desc             string
	url              string
	packager         string
	architecture     string
	filename         string
	has_architecture bool
	has_base         bool
	has_desc         bool
	has_url          bool
	has_packager     bool
	has_filename     bool
	sha256sum        string
	base64_sig       string
	has_sha256sum    bool
	has_base64_sig   bool
	build_date       i64
	install_date     i64
	size             i64
	isize            i64
	reason           InstallReason
	origin           PackageOrigin
	validation       u32
	licenses         []string
	groups           []string
	depends          []Dependency
	optdepends       []Dependency
	makedepends      []Dependency
	checkdepends     []Dependency
	conflicts        []Dependency
	provides         []Dependency
	replaces         []Dependency
	files            []PackageFile
	backup           []PackageBackup
	xdata            []PackageXdata
	// explicit legacy queries retain this metadata; default integrity uses SHA256/signatures.
	md5sum      string
	has_md5sum  bool
	scriptlet   bool
	diagnostics []string
mut:
	owner                &Handle   = unsafe { nil }
	database             &Database = unsafe { nil }
	local_path           string
	desc_loaded          bool
	files_loaded         bool
	scriptlet_loaded     bool
	load_error           string
	removes              []&Package
	old_package          &Package = unsafe { nil }
	download_bytes       i64
	download_size_loaded bool
}

pub fn version_satisfies(value string, dependency Dependency) bool {
	if dependency.mod !in [.equal, .at_least, .at_most, .greater_than, .less_than] { return true }
	cmp := pkg_vercmp(value, dependency.version())
	return match dependency.mod {
		.any { true }
		.equal { cmp == 0 }
		.at_least { cmp >= 0 }
		.at_most { cmp <= 0 }
		.greater_than { cmp > 0 }
		.less_than { cmp < 0 }
	}
}

pub fn (pkg &Package) satisfies(dependency Dependency) bool {
	if pkg.name == dependency.name() && version_satisfies(pkg.version, dependency) { return true }
	for provision in pkg.provides {
		if provision_satisfies(provision, dependency) {
			return true
		}
	}
	return false
}

pub fn provision_satisfies(provision Dependency, dependency Dependency) bool {
	return provision.name() == dependency.name()
		&& (dependency.mod == .any || (provision.mod == .equal && version_satisfies(provision.version(), dependency)))
}

pub fn (pkg &Package) find_file(path string) ?PackageFile {
	mut low := 0
	mut high := pkg.files.len
	for low < high {
		mid := low + (high - low) / 2
		if path == pkg.files[mid].name { return pkg.files[mid] }
		if path < pkg.files[mid].name { high = mid } else { low = mid + 1 }
	}
	return none
}

// local metadata failures are warnings; archive loaders reject these problems.
pub fn (pkg &Package) metadata_problems() []string {
	mut problems := []string{}
	if pkg.name == '' || pkg.version == '' {
		return ['name or version missing']
	}
	if pkg.name[0] == `.` || pkg.name[0] == `-` {
		problems << "package name cannot start with '.' or '-'"
	}
	for c in pkg.name {
		if !c.is_alnum() && c !in [`+`, `_`, `.`, `@`, `-`] {
			problems << 'package name contains invalid characters'
			break
		}
	}
	if pkg.version.count('-') > 1 || pkg.version.contains('/') {
		problems << 'package version contains invalid characters'
	}
	if pkg.name.len + pkg.version.len + 1 > 255 {
		problems << 'package name and version too long'
	}
	return problems
}

pub fn (pkg &Package) owner_handle() !&Handle {
	if pkg.owner == unsafe { nil } || pkg.owner.released { return AlpmError{ kind: .handle_null } }
	return pkg.owner
}

pub fn (pkg &Package) owner_database() !&Database {
	if pkg.database == unsafe { nil } {
		return AlpmError{ kind: .wrong_args, detail: 'package has no database' }
	}
	if !pkg.database.registered || pkg.database.owner.released {
		return AlpmError{ kind: .db_null }
	}
	return pkg.database
}
