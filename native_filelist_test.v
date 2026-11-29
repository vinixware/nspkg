module nspkg

import nspkg.engine

fn test_filelist_reuses_storage_and_retains_borrowed_files_after_metadata_changes() {
	mut core := &engine.Package{
		files: [engine.PackageFile{ name: 'file', size: 1, mode: 0o100644 }]
	}
	pkg := &Package{ core: core, owner: &Handle{ core: &engine.Handle{} } }
	view := pkg.get_files()
	first := view.contains('file') or { panic('missing file') }
	for _ in 0 .. 10 {
		assert pkg.get_files() == view
		assert pkg.get_files().files == first
	}
	core.files[0] = engine.PackageFile{ name: 'file', size: 2, mode: 0o100755 }
	assert pkg.get_files() == view
	second := view.contains('file') or { panic('missing updated file') }
	assert second != first
	assert second.size == 2 && second.mode == 0o100755
	assert first.size == 1 && first.mode == 0o100644
	core.files = []engine.PackageFile{}
	assert pkg.get_files().count == 0
	assert view.files == unsafe { nil }
	core.files << engine.PackageFile{ name: 'replacement' }
	assert pkg.get_files().contains('replacement') != none
	gc_collect()
	assert unsafe { cstring_to_vstring(first.name) } == 'file'
	assert first.size == 1
	assert second.size == 2
}
