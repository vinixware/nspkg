// public object identity and borrowed-list ownership live at the API boundary.
module nspkg

import nspkg.engine

fn C.GC_add_roots(voidptr, voidptr)
fn C.GC_remove_roots(voidptr, voidptr)

fn (handle &Handle) native_handle() !&engine.Handle {
	if handle == unsafe { nil } || handle.core == unsafe { nil } {
		return Errno.handle_null.ierror()
	}
	mut core := unsafe { handle.core }
	core.validate_handle()!
	return core
}

fn (handle &Handle) native_handle_preserving_error() !&engine.Handle {
	if handle == unsafe { nil } || handle.core == unsafe { nil } {
		return Errno.handle_null.ierror()
	}
	mut core := unsafe { handle.core }
	core.validate_handle_preserving_error()!
	return core
}

fn (handle &Handle) native_failure(kind Errno, detail string) IError {
	if handle == unsafe { nil } || handle.core == unsafe { nil } {
		return Errno.handle_null.ierror()
	}
	mut core := unsafe { handle.core }
	return core.set_error(unsafe { engine.Errno(kind) }, detail)
}

fn (mut handle Handle) native_retain() ! {
	// libc lists do not participate in V's GC graph. retain the owning handle
	// until explicit release, as the old manually allocated handle required.
	$if gcboehm ? {
		slot := unsafe { C.malloc(sizeof(voidptr)) }
		if slot == unsafe { nil } { return Errno.memory.ierror() }
		unsafe { *(&voidptr(slot)) = voidptr(handle) }
		C.GC_add_roots(slot, unsafe { &u8(slot) + sizeof(voidptr) })
		handle.root_anchor = slot
	}
}

fn (mut handle Handle) native_unretain() {
	$if gcboehm ? {
		slot := handle.root_anchor
		if slot != unsafe { nil } {
			C.GC_remove_roots(slot, unsafe { &u8(slot) + sizeof(voidptr) })
			C.free(slot)
			handle.root_anchor = unsafe { nil }
		}
	}
}

fn (handle &Handle) native_database(core &engine.Database) &DB {
	if core == unsafe { nil } { return unsafe { nil } }
	mut h := unsafe { handle }
	context := core.binding_context()
	if context != unsafe { nil } { h = unsafe { &Handle(context) } }
	key := u64(voidptr(core))
	if found := h.databases[key] { return found }
	db := &DB{ core: unsafe { core }, owner: h }
	h.databases[key] = db
	return db
}

fn (handle &Handle) native_package(core &engine.Package) &Package {
	if core == unsafe { nil } { return unsafe { nil } }
	mut h := unsafe { handle }
	context := core.binding_context()
	if context != unsafe { nil } { h = unsafe { &Handle(context) } }
	key := u64(voidptr(core))
	if found := h.packages[key] { return found }
	pkg := &Package{ core: unsafe { core }, owner: h }
	h.packages[key] = pkg
	return pkg
}

fn (handle &Handle) native_package_list(values []&engine.Package) &List {
	mut list := &List(unsafe { nil })
	for value in values { list = list.add(handle.native_package(value)) }
	return list
}

fn (handle &Handle) native_borrow_list(list &List) &List {
	mut h := unsafe { handle }
	if list != unsafe { nil } { h.owned_lists << unsafe { list } }
	return unsafe { list }
}

// Wrapper identity depends on the ordered pointer sequence. The concatenation
// owns the bytes, independently of any later changes to the input array.
fn native_pointer_list_key[T](label string, values []&T) string {
	if values.len == 0 { return label + '\x00' }
	pointers := unsafe { tos(values.data, values.len * int(sizeof(voidptr))) }
	return label + '\x00' + pointers
}

fn (handle &Handle) native_cached_packages(label string, values []&engine.Package) &List {
	key := native_pointer_list_key(label, values)
	if found := handle.lists[key] { return found }
	list := handle.native_package_list(values)
	mut h := unsafe { handle }
	h.lists[key] = list
	return handle.native_borrow_list(list)
}

fn (handle &Handle) native_database_list(values []&engine.Database) &List {
	key := native_pointer_list_key('databases', values)
	if found := handle.lists[key] { return found }
	mut list := &List(unsafe { nil })
	for value in values { list = list.add(handle.native_database(value)) }
	mut h := unsafe { handle }
	h.lists[key] = list
	return handle.native_borrow_list(list)
}

fn (handle &Handle) native_group(value &engine.Group) &Group {
	key := u64(voidptr(value))
	if existing := handle.groups[key] { return existing }
	mut h := unsafe { handle }
	group := &Group{ name: handle.native_buffer(value.name), packages: handle.native_cached_packages('group:${value.name}', value.packages) }
	h.groups[key] = group
	return group
}

fn native_owned_strings(values []string) &List {
	mut list := &List(unsafe { nil })
	for value in values { (&list).append_strdup(value) }
	return list
}

fn (handle &Handle) native_own_buffer(buffer voidptr) {
	mut h := unsafe { handle }
	if buffer != unsafe { nil } { h.owned_buffers << buffer }
}

fn (handle &Handle) native_buffer(text string) &u8 {
	data := unsafe { C.strdup(text.str) }
	handle.native_own_buffer(data)
	return data
}

fn (handle &Handle) native_strings(label string, values []string) &List {
	key := label + ':' + values.map('${it.len}:${it}').join('')
	if found := handle.lists[key] { return found }
	list := native_owned_strings(values)
	for node := unsafe { list }; node != unsafe { nil }; node = node.next {
		handle.native_own_buffer(node.data)
	}
	mut h := unsafe { handle }
	h.lists[key] = list
	return handle.native_borrow_list(list)
}

fn (handle &Handle) native_dependencies(label string, values []engine.Dependency) &List {
	key := label + ':' + values.map(it.compute_string()).join('\x00')
	if found := handle.lists[key] { return found }
	mut list := &List(unsafe { nil })
	mut h := unsafe { handle }
	for value in values {
		dependency := dep_from_string(value.compute_string())
		h.owned_dependencies << dependency
		list = list.add(dependency)
	}
	h.lists[key] = list
	return handle.native_borrow_list(list)
}

fn (list &List) native_packages() []&engine.Package {
	mut values := []&engine.Package{}
	for node := unsafe { list }; node != unsafe { nil }; node = node.next {
		if node.data != unsafe { nil } { values << unsafe { &Package(node.data) }.core }
	}
	return values
}

fn (list &List) native_databases() []&engine.Database {
	mut values := []&engine.Database{}
	for node := unsafe { list }; node != unsafe { nil }; node = node.next {
		if node.data != unsafe { nil } { values << unsafe { &DB(node.data) }.core }
	}
	return values
}

fn (list &List) native_strings() []string {
	mut values := []string{}
	for node := unsafe { list }; node != unsafe { nil }; node = node.next {
		if node.data != unsafe { nil } {
			values << cstring_to_vstring_or_none(unsafe { &u8(node.data) })
		}
	}
	return values
}

fn (list &List) native_dependencies() []engine.Dependency {
	mut values := []engine.Dependency{}
	for node := unsafe { list }; node != unsafe { nil }; node = node.next {
		if node.data != unsafe { nil } {
			values << engine_dependency(unsafe { &Depend(node.data) })
		}
	}
	return values
}

fn native_missing_list(values []engine.MissingDependency) &List {
	mut list := &List(unsafe { nil })
	for value in values {
		mut record := unsafe { &DepMissing(C.calloc(1, sizeof(DepMissing))) }
		if record == unsafe { nil } { break }
		record.target = unsafe { C.strdup(value.target.str) }
		record.causingpkg = if value.causing_package == '' {
			unsafe { nil }
		} else {
			unsafe { C.strdup(value.causing_package.str) }
		}
		record.depend = dep_from_string(value.dependency.compute_string())
		list = list.add(record)
	}
	return list
}

fn (handle &Handle) native_conflicts(values []engine.PackageConflict) &List {
	mut list := &List(unsafe { nil })
	for value in values {
		mut record := unsafe { &Conflict(C.calloc(1, sizeof(Conflict))) }
		if record == unsafe { nil } { break }
		record.package1 = handle.native_package(value.package1)
		record.package2 = handle.native_package(value.package2)
		record.reason = dep_from_string(value.reason.compute_string())
		list = list.add(record)
	}
	return list
}

fn (pkg &Package) native_metadata(description bool, files bool) ! {
	mut core := pkg.native_package()!
	if description && core.origin == .local_db {
		// be_local.c's LAZY_LOAD leaves partial fields available after a read error.
		core.load_description() or { return }
	}
	if files && core.origin == .local_db {
		core.load_files() or { return }
	}
}

fn (pkg &Package) native_signature_path() !string {
	mut core := pkg.owner.native_handle()!
	// signing.c verifies pkg->filename, including a sync record's relative name.
	if !pkg.core.has_filename { return core.set_error(.not_a_file, '') }
	return pkg.core.filename
}

fn native_bytes(data []u8, length &uint) !&u8 {
	if length == unsafe { nil } { return Errno.wrong_args.ierror() }
	buffer := unsafe { &u8(C.malloc(uint(data.len + 1))) }
	if buffer == unsafe { nil } { return Errno.memory.ierror() }
	unsafe {
		if data.len > 0 { vmemcpy(buffer, data.data, data.len) }
		buffer[data.len] = 0
		*length = uint(data.len)
	}
	return buffer
}

fn (handle &Handle) native_siglist(verification engine.SignatureVerification) ?&SigList {
	values := verification.results
	mut list := &SigList{ count: uint(values.len), results: unsafe { &SigResult(C.calloc(uint(values.len), sizeof(SigResult))) } }
	if values.len > 0 && list.results == unsafe { nil } {
		engine.release_signature_keys(verification.key_data)
		mut core := unsafe { handle.core }
		core.set_error(.memory, 'allocate signature results')
		return none
	}
	// transfer every reference before an unknown-key fingerprint allocation can fail.
	for index, value in values {
		data := verification.key_data[index]
		view := engine.signature_key_view(data)
		unsafe {
			list.results[index] = SigResult{
				key:      PGPKey{
					data:        data
					fingerprint: view.fingerprint
					uid:         view.uid
					name:        view.name
					email:       view.email
					created:     value.key.created
					expires:     value.key.expires
					length:      value.key.length
					revoked:     u32(value.key.revoked)
				}
				status:   SigStatus(value.status)
				validity: SigValidity(value.validity)
			}
		}
	}
	for index, value in values {
		if verification.key_data[index] == unsafe { nil } {
			buffer := unsafe { C.strdup(value.key.fingerprint.str) }
			if buffer == unsafe { nil } {
				mut core := unsafe { handle.core }
				list.cleanup() or {
					core.set_error(.memory, 'allocate signature fingerprint; cleanup: ' + err.msg())
					return none
				}
				core.set_error(.memory, 'allocate signature fingerprint')
				return none
			}
			unsafe { list.results[index].key.fingerprint = buffer }
		}
	}
	return list
}

struct NativeFiles {
	values []File
}

fn (storage &NativeFiles) matches(files []engine.PackageFile) bool {
	if storage.values.len != files.len { return false }
	for index, file in files {
		value := storage.values[index]
		if value.name != file.name.str || value.size != file.size || value.mode != file.mode {
			return false
		}
	}
	return true
}

fn (db &DB) native_database() !&engine.Database {
	if db == unsafe { nil } || db.core == unsafe { nil } { return Errno.db_null.ierror() }
	db.owner.native_handle()!
	mut core := unsafe { db.core }
	core.validate_database()!
	return core
}

fn (pkg &Package) native_package() !&engine.Package {
	if pkg == unsafe { nil } || pkg.core == unsafe { nil } { return Errno.wrong_args.ierror() }
	pkg.owner.native_handle()!
	return pkg.core
}

fn (db &DB) native_database_preserving_error() !&engine.Database {
	if db == unsafe { nil } || db.core == unsafe { nil } { return Errno.db_null.ierror() }
	if db.owner == unsafe { nil } || db.owner.core == unsafe { nil } {
		return Errno.handle_null.ierror()
	}
	mut core := unsafe { db.core }
	core.validate_database_preserving_error()!
	return core
}
