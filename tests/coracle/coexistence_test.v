module coracle

import nspkg
import os

fn test_public_facade_and_frozen_c_oracle_have_independent_handles() ! {
	base := os.join_path(os.vtmp_dir(), 'alpm-facade-oracle-${os.getpid()}')
	os.mkdir_all(os.join_path(base, 'public'))!
	os.mkdir_all(os.join_path(base, 'reference'))!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	public := nspkg.initialize('/', os.join_path(base, 'public'))!
	defer { public.release() or { eprintln(err) } }
	reference := initialize('/', os.join_path(base, 'reference'))!
	defer { reference.release() or { eprintln(err) } }
	assert voidptr(public) != voidptr(reference)
	public.option_add_ignore_pkg('public-only')!
	reference.option_add_ignore_pkg('reference-only')!
	mut public_items := public.option_get_ignore_pkgs()
	mut reference_items := reference.option_get_ignore_pkgs()
	assert public_items.strs() == ['public-only']
	assert reference_items.strs() == ['reference-only']
	assert public.get_localdb()!.get_pkgcache() == none
	assert reference.get_localdb()!.get_pkgcache() == none
}
