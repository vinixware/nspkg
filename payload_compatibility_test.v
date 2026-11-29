module nspkg

#flag -lalpm
#include <alpm.h>

fn C.alpm_depmissing_free(&DepMissing)
fn C.alpm_fileconflict_free(&FileConflict)

fn test_dependency_payloads_can_be_freed_by_either_implementation() {
	for native in [false, true] {
		mut missing := unsafe { &DepMissing(C.calloc(1, sizeof(DepMissing))) }
		assert missing != unsafe { nil }
		missing.target = unsafe { C.strdup(c'client') }
		missing.depend = dep_from_string('library>=2')
		missing.causingpkg = unsafe { C.strdup(c'library') }
		if native { missing.free() } else { C.alpm_depmissing_free(missing) }
		mut conflict := unsafe { &FileConflict(C.calloc(1, sizeof(FileConflict))) }
		assert conflict != unsafe { nil }
		conflict.target = unsafe { C.strdup(c'client') }
		conflict.file = unsafe { C.strdup(c'usr/bin/client') }
		conflict.ctarget = unsafe { C.strdup(c'other') }
		if native { conflict.free() } else { C.alpm_fileconflict_free(conflict) }
	}
	unsafe { (&DepMissing(nil)).free() }
	unsafe { (&FileConflict(nil)).free() }
}
