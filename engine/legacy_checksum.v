// the existing V API retains the package methods removed by pacman bdedf621.
// behavior follows package.c, util.c and be_sync.c immediately before that change.
module engine

pub fn (mut handle Handle) check_package_md5sum(pkg &Package) int {
	handle.check() or { return -1 }
	if pkg == unsafe { nil } || pkg.origin != .sync_db || voidptr(pkg.owner) != voidptr(handle) {
		handle.fail(.wrong_args, 'MD5 package checks require a sync package from this handle')
		return -1
	}
	if !pkg.has_filename && pkg.filename == '' {
		handle.fail(.wrong_args, 'package has no filename')
		return -1
	}
	cached := handle.find_cached_file(pkg.filename) or { return -1 }
	if !cached.found { return -1 }
	computed := compute_md5sum(cached.path) or { return -1 }
	if !pkg.has_md5sum { return -1 }
	if pkg.md5sum != computed {
		handle.fail(.pkg_invalid, pkg.filename)
		return -1
	}
	return 0
}
