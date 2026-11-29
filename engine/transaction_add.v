// target admission follows pacman lib/libalpm/add.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

pub fn (mut handle Handle) add_package(pointer &Package) ! {
	handle.check()!
	if pointer == unsafe { nil } || pointer.origin == .local_db || voidptr(pointer.owner) != voidptr(handle) {
		return handle.fail(.wrong_args, 'install target must belong to this handle and come from an archive or sync database')
	}
	mut trans := handle.current_transaction()!
	if trans.state != .initialized { return handle.fail(.trans_not_initialized, '') }
	if existing := find_package(trans.add, pointer.name) {
		if voidptr(existing) == voidptr(pointer) { return }
		return handle.fail(.trans_dup_target, pointer.name)
	}
	mut local := handle.local_database()!
	local.ensure_package_cache()!
	if installed := local.by_name[pointer.name] {
		comparison := pkg_vercmp(pointer.version, installed.version)
		if comparison == 0 {
			if trans.flags.has(.needed) {
				handle.log(.warning, localized_message('%s-%s is up to date -- skipping\n', installed.name, installed.version))
				return
			} else if !trans.flags.has(.download_only) {
				handle.log(.warning, localized_message('%s-%s is up to date -- reinstalling\n', installed.name, installed.version))
			}
		} else if comparison < 0 && !trans.flags.has(.download_only) {
			handle.log(.warning, localized_message('downgrading package %s (%s => %s)\n', installed.name, installed.version, pointer.version))
		}
	}
	mut pkg := unsafe { pointer }
	pkg.reason = .explicit
	trans.add << pkg
}
