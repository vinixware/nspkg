// C reference based on the public API at 3d0a6ea; never a production backend.
module coracle

#flag -I/usr/include
#flag -lalpm
#flag -std=gnu99

#include "@DIR/native_oracle.h"

struct C.Archive {}

fn C.archive_error_string(&C.Archive) &char

struct C.Archive_acl {}

struct C.Archive_entry {}

struct C.Archive_entry_linkresolver {}

type Size_t = u32
type Ulong = u32
type Ushort = u16
type Uint = u32
type U_int8_t = u8
type U_int16_t = u16
type U_int32_t = u32
type U_int64_t = u64

type Time_t = i64
type Off_t = i64
type Pid_t = int
type Uid_t = u32
type Gid_t = u32
type Mode_t = u32
type Dev_t = u64
type Ino_t = u64
type Nlink_t = u64
type Blksize_t = i64
type Blkcnt_t = i64
type Clock_t = i64
type Clockid_t = int
type Timer_t = voidptr
type Suseconds_t = i64
type Useconds_t = u32
type Syscall_slong_t = i64
type Off64_t = i64

struct C.Timespec {
	tv_sec  Time_t
	tv_nsec Syscall_slong_t
}

type La_int64_t = i64
type La_uint64_t = u64
type La_ssize_t = int

pub fn (list &List) get_pkg() ?&Package {
	data := unsafe { &Package(list.data) }
	return if data == unsafe { nil } { none } else { data }
}

pub fn (list &List) get_db() ?&DB {
	data := unsafe { &DB(list.data) }
	return if data == unsafe { nil } { none } else { data }
}

pub fn (list &List) get_str() ?string {
	data := unsafe { &u8(list.data) }
	return if data == unsafe { nil } { none } else { unsafe { data.vstring() } }
}

pub fn (list &List) get_group() ?&Group {
	data := unsafe { &Group(list.data) }
	return if data == unsafe { nil } { none } else { data }
}

pub fn (list &List) get_backup() ?&Backup {
	if list.data == unsafe { nil } {
		return none
	}
	return &Backup(list.data)
}

pub fn (b &Backup) get_name() string {
	return cstring_to_vstring_or_none(b.name)
}

pub fn (b &Backup) get_hash() string {
	return cstring_to_vstring_or_none(b.hash)
}

pub fn (list &List) get_depend() ?&Depend {
	data := unsafe { &Depend(list.data) }
	return if data == unsafe { nil } { none } else { data }
}

pub fn (mut list List) pkgs() []&Package {
	mut out := []&Package{}
	for list != unsafe { nil } {
		if pkg := list.get_pkg() {
			out << pkg
		} else {
			break
		}
		list = list.next
	}
	return out
}

pub fn (mut list List) dbs() []&DB {
	mut out := []&DB{}
	for list != unsafe { nil } {
		if db := list.get_db() {
			out << db
		} else {
			break
		}
		list = list.next
	}
	return out
}

pub fn (mut list List) strs() []string {
	mut out := []string{}
	for list != unsafe { nil } {
		if s := list.get_str() {
			out << s
		} else {
			break
		}
		list = list.next
	}
	return out
}

pub fn (mut list List) groups() []&Group {
	mut out := []&Group{}
	for list != unsafe { nil } {
		if s := list.get_group() {
			out << s
		} else {
			break
		}
		list = list.next
	}
	return out
}

pub fn (mut list List) depends() []&Depend {
	mut out := []&Depend{}
	for list != unsafe { nil } {
		if s := list.get_depend() {
			out << s
		} else {
			break
		}
		list = list.next
	}
	return out
}

pub struct HandleW {
pub mut:
	handle &Handle = unsafe { nil }
	err    Errno
}

pub struct Handle {}

pub struct DB {}

pub struct Package {}

pub struct PkgXdata {
	name  &u8 = unsafe { nil }
	value &u8 = unsafe { nil }
}

type Time = i64

pub struct File {
	name &u8 = unsafe { nil }
	size i64
	mode u32
}

pub struct Filelist {
	count uint
	files &File = unsafe { nil }
}

pub struct Backup {
	name &u8 = unsafe { nil }
	hash &u8 = unsafe { nil }
}

fn C.oracle_alpm_filelist_contains(filelist &Filelist, path &u8) &File

fn C.oracle_alpm_find_group_pkgs(dbs &List, name &u8) &List

pub fn (filelist &Filelist) contains(path string) ?&File {
	res := C.oracle_alpm_filelist_contains(filelist, path.str)
	return if res == unsafe { nil } {
		none
	} else {
		res
	}
}

pub struct Group {
pub mut:
	name     &u8   = unsafe { nil }
	packages &List = unsafe { nil }
}

pub fn (group &Group) get_name() string {
	return cstring_to_vstring_or_none(group.name)
}

pub fn (dbs &List) find_group_pkgs(name string) &List {
	return C.oracle_alpm_find_group_pkgs(dbs, name.str)
}

pub enum Errno {
	ok = 0
	memory
	system
	badperms
	not_a_file
	not_a_dir
	wrong_args
	disk_space
	handle_null
	handle_not_null
	handle_lock
	db_open
	db_create
	db_null
	db_not_null
	db_not_found
	db_invalid
	db_invalid_sig
	db_version
	db_write
	db_remove
	server_bad_url
	server_none
	trans_not_null
	trans_null
	trans_dup_target
	trans_dup_filename
	trans_not_initialized
	trans_not_prepared
	trans_abort
	trans_type
	trans_not_locked
	trans_hook_failed
	pkg_not_found
	pkg_ignored
	pkg_invalid
	pkg_invalid_checksum
	pkg_invalid_sig
	pkg_missing_sig
	pkg_open
	pkg_cant_remove
	pkg_invalid_name
	pkg_invalid_arch
	sig_missing
	sig_invalid
	unsatisfied_deps
	conflicting_deps
	file_conflicts
	retrieve_prepare
	retrieve
	invalid_regex
	libarchive
	libcurl
	external_download
	gpgme
	missing_capability_signatures
}

fn C.oracle_alpm_errno(handle &Handle) Errno

fn C.oracle_alpm_strerror(err Errno) &u8

fn C.oracle_alpm_initialize(root &u8, dbpath &u8, err &Errno) &Handle

fn C.oracle_alpm_release(handle &Handle) int

pub fn (handle &Handle) errno() Errno {
	return C.oracle_alpm_errno(handle)
}

pub fn (err Errno) strerror() string {
	return unsafe { C.oracle_alpm_strerror(err).vstring() }
}

pub fn (err Errno) ierror() IError {
	return error_with_code(err.strerror(), int(err))
}

pub fn (handle &Handle) error() IError {
	return handle.errno().ierror()
}

pub fn initialize(root string, dbpath string) !&Handle {
	mut err := Errno.ok
	handle := C.oracle_alpm_initialize(root.str, dbpath.str, &err)
	return if err != .ok {
		err.ierror()
	} else if handle == unsafe { nil } {
		error('handle is NULL')
	} else {
		handle
	}
}

pub fn (handle &Handle) release() ! {
	if C.oracle_alpm_release(handle) != 0 {
		return handle.error()
	}
}

// the values of a @[flag] enum are bit positions, not masks: V turns
// `database = 10` into 1 << 10, libalpm's ALPM_SIG_DATABASE. alpm_test.v
// checks every flag enum against libalpm's own constants
@[flag]
pub enum SigLevel {
	package              = 0
	package_optional     = 1
	package_marginal_ok  = 2
	package_unknown_ok   = 3
	database             = 10
	database_optional    = 11
	database_marginal_ok = 12
	database_unknown_ok  = 13
	use_default          = 30
}

pub enum SigStatus {
	valid
	key_expired
	sig_expired
	key_unknown
	key_disabled
	invalid
}

pub enum SigValidity {
	full
	marginal
	never
	unknown
}

pub struct PGPKey {
pub mut:
	data        voidptr = unsafe { nil }
	fingerprint &u8     = unsafe { nil }
	uid         &u8     = unsafe { nil }
	name        &u8     = unsafe { nil }
	email       &u8     = unsafe { nil }
	created     Time
	expires     Time
	length      u32
	revoked     u32
}

pub struct SigResult {
pub mut:
	key      PGPKey
	status   SigStatus
	validity SigValidity
}

pub struct SigList {
pub mut:
	count   uint
	results &SigResult = unsafe { nil }
}

fn C.oracle_alpm_pkg_check_pgp_signature(pkg &Package, siglist &SigList) int

fn C.oracle_alpm_db_check_pgp_signature(db &DB, siglist &SigList) int

fn C.oracle_alpm_siglist_cleanup(siglist &SigList) int

fn C.oracle_alpm_decode_signature(base64_data &u8, data &&u8, data_len &uint) int

fn C.oracle_alpm_extract_keyid(handle &Handle, identifier &u8, sig &u8, len uint, keys &&List) int

pub fn (pkg &Package) check_pgp_signature() ?&SigList {
	mut siglist := &SigList{}
	return if C.oracle_alpm_pkg_check_pgp_signature(pkg, siglist) != 0 { none } else { siglist }
}

pub fn (db &DB) check_pgp_signature() ?&SigList {
	mut siglist := &SigList{}
	return if C.oracle_alpm_db_check_pgp_signature(db, siglist) != 0 { none } else { siglist }
}

pub fn (siglist &SigList) cleanup() ! {
	if C.oracle_alpm_siglist_cleanup(siglist) != 0 {
		return error('failed to cleanup siglist')
	}
}

pub fn decode_signature(base64_data string, data_len &uint) !&u8 {
	if data_len == unsafe { nil } { return Errno.wrong_args.ierror() }
	unsafe { *data_len = 0 }
	mut data := &u8(unsafe { nil })
	if C.oracle_alpm_decode_signature(base64_data.str, &data, data_len) != 0 {
		return Errno.sig_invalid.ierror()
	}
	return data
}

fn C.oracle_alpm_decode_signature(&u8, &&u8, &uint) int
fn C.oracle_alpm_extract_keyid(&Handle, &u8, &u8, uint, &&List) int

pub fn (handle &Handle) extract_keyid(identifier string, sig &u8, len uint) !&List {
	if handle == unsafe { nil } { return Errno.handle_null.ierror() }
	if int(len) < 0 || (sig == unsafe { nil } && len != 0) { return Errno.wrong_args.ierror() }
	mut keys := &List(unsafe { nil })
	if len == 0 { return keys }
	if C.oracle_alpm_extract_keyid(handle, identifier.str, sig, len, &keys) != 0 {
		return handle.error()
	}
	return keys
}

pub enum Depmod {
	any = 1
	equal
	at_least
	at_most
	greater_than
	less_than
}

pub enum FileConflictType {
	target = 1
	filesystem
}

pub struct Depend {
pub mut:
	name      &u8 = unsafe { nil }
	version   &u8 = unsafe { nil }
	desc      &u8 = unsafe { nil }
	name_hash u64
	mod       Depmod
}

pub fn (dep Depend) get_name() string {
	return cstring_to_vstring_or_none(dep.name)
}

pub fn (dep Depend) get_version() string {
	return cstring_to_vstring_or_none(dep.version)
}

pub fn (dep Depend) get_desc() string {
	return cstring_to_vstring_or_none(dep.desc)
}

pub struct DepMissing {
pub mut:
	target     &u8     = unsafe { nil }
	depend     &Depend = unsafe { nil }
	causingpkg &u8     = unsafe { nil }
}

pub struct Conflict {
pub mut:
	package1 &Package = unsafe { nil }
	package2 &Package = unsafe { nil }
	reason   &Depend  = unsafe { nil }
}

pub struct FileConflict {
pub mut:
	target  &u8 = unsafe { nil }
	type_   FileConflictType
	file    &u8 = unsafe { nil }
	ctarget &u8 = unsafe { nil }
}

fn C.oracle_alpm_checkdeps(handle &Handle, pkglist &List, remove &List, upgrade &List, reversedeps int) &List

fn C.oracle_alpm_find_dbs_satisfier(handle &Handle, dbs &List, depstring &u8) &Package

fn C.oracle_alpm_checkconflicts(handle &Handle, pkglist &List) &List

fn C.oracle_alpm_conflict_free(conflict &Conflict)

pub fn (handle &Handle) checkdeps(pkglist &List, remove &List, upgrade &List, reversedeps int) &List {
	return C.oracle_alpm_checkdeps(handle, pkglist, remove, upgrade, reversedeps)
}

pub fn (pkgs &List) find_satisfier(depstring string) ?&Package {
	result := C.oracle_alpm_find_satisfier(pkgs, depstring.str)
	return if result == unsafe { nil } { none } else { result }
}

fn C.oracle_alpm_find_satisfier(&List, &u8) &Package

pub fn (handle &Handle) find_dbs_satisfier(dbs &List, depstring string) ?&Package {
	res := C.oracle_alpm_find_dbs_satisfier(handle, dbs, depstring.str)
	return if res == unsafe { nil } { none } else { res }
}

pub fn (handle &Handle) checkconflicts(pkglist &List) &List {
	return C.oracle_alpm_checkconflicts(handle, pkglist)
}

// preserve the public pointer layout until packages and lists are native too.
// libc owns these buffers so existing callers can still pass them to C libalpm.
pub fn (dep &Depend) compute_string() string {
	text := C.oracle_alpm_dep_compute_string(dep)
	if text == unsafe { nil } { return '' }
	defer { C.free(text) }
	return unsafe { cstring_to_vstring(text) }
}

fn C.oracle_alpm_dep_compute_string(&Depend) &u8
fn C.oracle_alpm_dep_from_string(&u8) &Depend
fn C.oracle_alpm_dep_free(&Depend)

pub fn dep_from_string(depstring string) &Depend {
	return C.oracle_alpm_dep_from_string(depstring.str)
}

pub fn (dep &Depend) free() {
	if dep == unsafe { nil } { return }
	C.oracle_alpm_dep_free(dep)
}

pub fn (conflict &FileConflict) free() {
	if conflict == unsafe { nil } { return }
	C.free(conflict.ctarget)
	C.free(conflict.file)
	C.free(conflict.target)
	C.free(conflict)
}

pub fn (miss &DepMissing) free() {
	if miss == unsafe { nil } { return }
	miss.depend.free()
	C.free(miss.target)
	C.free(miss.causingpkg)
	C.free(miss)
}

pub fn (conflict &Conflict) free() {
	C.oracle_alpm_conflict_free(conflict)
}

pub enum EventType {
	checkdeps_start = 1
	checkdeps_done
	fileconflicts_start
	fileconflicts_done
	resolvedeps_start
	resolvedeps_done
	interconflicts_start
	interconflicts_done
	transaction_start
	transaction_done
	package_operation_start
	package_operation_done
	integrity_start
	integrity_done
	load_start
	load_done
	scriptlet_info
	db_retrieve_start
	db_retrieve_done
	db_retrieve_failed
	pkg_retrieve_start
	pkg_retrieve_done
	pkg_retrieve_failed
	diskspace_start
	diskspace_done
	optdep_removal
	database_missing
	keyring_start
	keyring_done
	key_download_start
	key_download_done
	pacnew_created
	pacsave_created
	hook_start
	hook_done
	hook_run_start
	hook_run_done
}

pub struct EventAny {
	type_ EventType
}

pub enum PackageOperation {
	install = 1
	upgrade
	reinstall
	downgrade
	remove
}

pub struct EventPackageOperation {
pub mut:
	type_     EventType
	operation PackageOperation
	oldpkg    &Package = unsafe { nil }
	newpkg    &Package = unsafe { nil }
}

pub struct EventOptDepRemoval {
pub mut:
	type_  EventType
	pkg    &Package = unsafe { nil }
	optdep &Depend  = unsafe { nil }
}

pub struct EventScriptletInfo {
pub mut:
	type_ EventType
	line  &u8 = unsafe { nil }
}

pub struct EventDatabaseMissing {
pub mut:
	type_  EventType
	dbname &u8 = unsafe { nil }
}

pub struct EventPkgDownload {
pub mut:
	type_ EventType
	file  &u8 = unsafe { nil }
}

pub struct EventPacnewCreated {
pub mut:
	type_          EventType
	from_noupgrade i32
	oldpkg         &Package = unsafe { nil }
	newpkg         &Package = unsafe { nil }
	file           &u8      = unsafe { nil }
}

pub struct EventPacsaveCreated {
pub mut:
	type_  EventType
	oldpkg &Package = unsafe { nil }
	file   &u8      = unsafe { nil }
}

pub enum HookWhen {
	pre_transaction = 1
	post_transaction
}

pub struct EventHook {
pub mut:
	type_ EventType
	when  HookWhen
}

pub struct EventHookRun {
pub mut:
	type_    EventType
	name     &u8 = unsafe { nil }
	desc     &u8 = unsafe { nil }
	position uint
	total    uint
}

pub struct EventPkgRetrieve {
pub mut:
	type_      EventType
	num        uint
	total_size i64
}

union Event {
pub mut:
	type_             EventType
	any               EventAny
	package_operation EventPackageOperation
	optdep_removal    EventOptDepRemoval
	scriptlet_info    EventScriptletInfo
	database_missing  EventDatabaseMissing
	pkgdownload       EventPkgDownload
	pacnew_created    EventPacnewCreated
	pacsave_created   EventPacsaveCreated
	hook              EventHook
	hook_run          EventHookRun
	pkg_retrieve      EventPkgRetrieve
}

type CbEvent = fn (voidptr, &Event)

pub enum QuestionType {
	install_ignorepkg = 1 << 0
	replace_pkg       = 1 << 1
	conflict_pkg      = 1 << 2
	corrupted_pkg     = 1 << 3
	remove_pkgs       = 1 << 4
	select_provider   = 1 << 5
	import_key        = 1 << 6
}

pub struct QuestionAny {
pub mut:
	type_  QuestionType
	answer i32
}

pub struct QuestionInstallIgnorePkg {
pub mut:
	type_   QuestionType
	install i32
	pkg     &Package = unsafe { nil }
}

pub struct QuestionReplace {
pub mut:
	type_   QuestionType
	replace i32
	oldpkg  &Package = unsafe { nil }
	newpkg  &Package = unsafe { nil }
	newdb   &DB      = unsafe { nil }
}

pub struct QuestionConflict {
pub mut:
	type_    QuestionType
	remove_  i32
	conflict &Conflict = unsafe { nil }
}

pub struct QuestionCorrupted {
pub mut:
	type_    QuestionType
	remove_  i32
	filepath &u8 = unsafe { nil }
	reason   Errno
}

pub struct QuestionRemovePkgs {
pub mut:
	type_    QuestionType
	skip     i32
	packages &List = unsafe { nil }
}

pub struct QuestionSelectProvider {
pub mut:
	type_     QuestionType
	use_index i32
	providers &List   = unsafe { nil }
	depend    &Depend = unsafe { nil }
}

pub struct QuestionImportKey {
pub mut:
	type_       QuestionType
	import_     i32
	uid         &u8 = unsafe { nil }
	fingerprint &u8 = unsafe { nil }
}

union Question {
pub mut:
	type_             QuestionType
	any               QuestionAny
	install_ignorepkg QuestionInstallIgnorePkg
	replace           QuestionReplace
	conflict          QuestionConflict
	corrupted         QuestionCorrupted
	remove_pkgs       QuestionRemovePkgs
	select_provider   QuestionSelectProvider
	import_key        QuestionImportKey
}

type CbQuestion = fn (voidptr, &Question)

pub enum Progress {
	add_start
	upgrade_start
	downgrade_start
	reinstall_start
	remove_start
	conflicts_start
	diskspace_start
	integrity_start
	load_start
	keyring_start
}

type CbProgress = fn (voidptr, Progress, &u8, i32, uint, uint)

pub enum DownloadEventType {
	init
	progress
	retry
	completed
}

pub struct DownloadEventInit {
pub mut:
	optional i32
}

pub struct DownloadEventProgress {
pub mut:
	downloaded i64
	total      i64
}

pub struct DownloadEventRetry {
pub mut:
	resume i32
}

pub struct DownloadEventCompleted {
pub mut:
	total  i64
	result i32
}

type CbDownload = fn (voidptr, &u8, DownloadEventType, voidptr)
type CbFetch = fn (voidptr, &u8, &u8, i32) i32

fn C.oracle_alpm_get_localdb(handle &Handle) &DB

fn C.oracle_alpm_get_syncdbs(handle &Handle) &List

fn C.oracle_alpm_register_syncdb(handle &Handle, treename &u8, level int) &DB

fn C.oracle_alpm_unregister_all_syncdbs(handle &Handle) int

fn C.oracle_alpm_db_unregister(db &DB) int

fn C.oracle_alpm_db_get_handle(db &DB) &Handle

fn C.oracle_alpm_db_get_name(db &DB) &u8

fn C.oracle_alpm_db_get_siglevel(db &DB) int

fn C.oracle_alpm_db_get_valid(db &DB) int

fn C.oracle_alpm_db_get_servers(db &DB) &List

fn C.oracle_alpm_db_set_servers(db &DB, servers &List) int

fn C.oracle_alpm_db_add_server(db &DB, url &u8) int

fn C.oracle_alpm_db_remove_server(db &DB, url &u8) int

fn C.oracle_alpm_db_get_cache_servers(db &DB) &List

fn C.oracle_alpm_db_set_cache_servers(db &DB, servers &List) int

fn C.oracle_alpm_db_add_cache_server(db &DB, url &u8) int

fn C.oracle_alpm_db_remove_cache_server(db &DB, url &u8) int

fn C.oracle_alpm_db_update(handle &Handle, dbs &List, force int) int

fn C.oracle_alpm_db_get_pkg(db &DB, name &u8) &Package

fn C.oracle_alpm_db_get_pkgcache(db &DB) &List

fn C.oracle_alpm_db_get_group(db &DB, name &u8) &Group

fn C.oracle_alpm_db_get_groupcache(db &DB) &List

fn C.oracle_alpm_db_search(db &DB, needles &List, ret &&List) int

pub fn (handle &Handle) get_localdb() !&DB {
	mut out := C.oracle_alpm_get_localdb(handle)
	return if out == unsafe { nil } { handle.error() } else { out }
}

pub fn (handle &Handle) get_syncdbs() !&List {
	mut out := C.oracle_alpm_get_syncdbs(handle)
	return if out == unsafe { nil } { handle.error() } else { out }
}

pub fn (handle &Handle) register_syncdb(treename string, level int) !&DB {
	mut out := C.oracle_alpm_register_syncdb(handle, treename.str, level)
	return if out == unsafe { nil } { handle.error() } else { out }
}

pub fn (handle &Handle) unregister_all_syncdbs() ! {
	if C.oracle_alpm_unregister_all_syncdbs(handle) != 0 {
		return handle.error()
	}
}

pub fn (db &DB) unregister() ! {
	if C.oracle_alpm_db_unregister(db) != 0 {
		return db.get_handle().error()
	}
}

pub fn (db &DB) get_handle() &Handle {
	return C.oracle_alpm_db_get_handle(db)
}

pub fn (db &DB) get_name() string {
	return unsafe { C.oracle_alpm_db_get_name(db).vstring() }
}

pub fn (db &DB) get_siglevel() SigLevel {
	return unsafe { SigLevel(C.oracle_alpm_db_get_siglevel(db)) }
}

pub fn (db &DB) get_valid() !bool {
	return if C.oracle_alpm_db_get_valid(db) == 0 {
		true
	} else {
		db.get_handle().error()
	}
}

pub fn (db &DB) get_servers() &List {
	return C.oracle_alpm_db_get_servers(db)
}

pub fn (db &DB) set_servers(servers &List) ! {
	if C.oracle_alpm_db_set_servers(db, servers) != 0 {
		return db.get_handle().error()
	}
}

pub fn (db &DB) add_server(url string) ! {
	if C.oracle_alpm_db_add_server(db, url.str) != 0 {
		return db.get_handle().error()
	}
}

pub fn (db &DB) remove_server(url string) ! {
	if C.oracle_alpm_db_remove_server(db, url.str) != 0 {
		return db.get_handle().error()
	}
}

pub fn (db &DB) get_cache_servers() ?&List {
	out := C.oracle_alpm_db_get_cache_servers(db)
	return if out == unsafe { nil } { none } else { out }
}

pub fn (db &DB) set_cache_servers(servers &List) ! {
	if C.oracle_alpm_db_set_cache_servers(db, servers) != 0 {
		return db.get_handle().error()
	}
}

pub fn (db &DB) add_cache_server(url string) ! {
	if C.oracle_alpm_db_add_cache_server(db, url.str) != 0 {
		return db.get_handle().error()
	}
}

pub fn (db &DB) remove_cache_server(url string) ! {
	if C.oracle_alpm_db_remove_cache_server(db, url.str) != 0 {
		return db.get_handle().error()
	}
}

// db_update updates the sync dbs. it answers whether anything was downloaded:
// libalpm returns 0 after a download, 1 when the dbs are all current (only
// possible without force, an "up to date" answer) and -1 on error. the up to
// date case is a success, not an error
pub fn (handle &Handle) db_update(dbs &List, force bool) !bool {
	ret := C.oracle_alpm_db_update(handle, dbs, int(force))
	return if ret < 0 {
		handle.error()
	} else {
		ret == 0
	}
}

pub fn (db &DB) get_pkg(name string) ?&Package {
	out := C.oracle_alpm_db_get_pkg(db, name.str)
	return if out == unsafe { nil } { none } else { out }
}

pub fn (db &DB) get_pkgcache() ?&List {
	out := C.oracle_alpm_db_get_pkgcache(db)
	return if out == unsafe { nil } { none } else { out }
}

pub fn (db &DB) get_group(name string) ?&Group {
	out := C.oracle_alpm_db_get_group(db, name.str)
	return if out == unsafe { nil } { none } else { out }
}

pub fn (db &DB) get_groupcache() ?&List {
	out := C.oracle_alpm_db_get_groupcache(db)
	return if out == unsafe { nil } { none } else { out }
}

pub fn (db &DB) search(needles &List) !&List {
	mut out := &List(unsafe { nil })
	if C.oracle_alpm_db_search(db, needles, &out) != 0 {
		return db.get_handle().error()
	}
	return out
}

// bit positions, as for SigLevel
@[flag]
pub enum DBUsage {
	sync    = 0
	search  = 1
	install = 2
	upgrade = 3
}

// db_usage_all is ALPM_DB_USAGE_ALL. a flag enum member is one bit, so the
// four together are a constant
pub const db_usage_all = DBUsage.sync | .search | .install | .upgrade

fn C.oracle_alpm_db_set_usage(db &DB, usage int) int

pub fn (db &DB) set_usage(usage DBUsage) ! {
	if C.oracle_alpm_db_set_usage(db, int(usage)) != 0 {
		return db.get_handle().error()
	}
}

fn C.oracle_alpm_db_get_usage(db &DB, usage &int) int

pub fn (db &DB) get_usage() ?DBUsage {
	mut usage := int(0)
	return if C.oracle_alpm_db_get_usage(db, &usage) != -0 {
		none
	} else {
		DBUsage.from(usage) or { none }
	}
}

// bit positions, as for SigLevel
@[flag]
pub enum LogLevel {
	error    = 0
	warning  = 1
	debug    = 2
	function = 3
}

type CbLog = fn (voidptr, LogLevel, &u8, voidptr)

@[c2v_variadic]
fn C.oracle_alpm_logaction(handle &Handle, prefix &u8, fmt &u8) int

fn C.oracle_alpm_option_get_logcb(handle &Handle) CbLog

fn C.oracle_alpm_option_get_logcb_ctx(handle &Handle) voidptr

fn C.oracle_alpm_option_set_logcb(handle &Handle, cb CbLog, ctx voidptr) int

fn C.oracle_alpm_option_get_dlcb(handle &Handle) CbDownload

fn C.oracle_alpm_option_get_dlcb_ctx(handle &Handle) voidptr

fn C.oracle_alpm_option_set_dlcb(handle &Handle, cb CbDownload, ctx voidptr) int

fn C.oracle_alpm_option_get_fetchcb(handle &Handle) CbFetch

fn C.oracle_alpm_option_get_fetchcb_ctx(handle &Handle) voidptr

fn C.oracle_alpm_option_set_fetchcb(handle &Handle, cb CbFetch, ctx voidptr) int

fn C.oracle_alpm_option_get_eventcb(handle &Handle) CbEvent

fn C.oracle_alpm_option_get_eventcb_ctx(handle &Handle) voidptr

fn C.oracle_alpm_option_set_eventcb(handle &Handle, cb CbEvent, ctx voidptr) int

fn C.oracle_alpm_option_get_questioncb(handle &Handle) CbQuestion

fn C.oracle_alpm_option_get_questioncb_ctx(handle &Handle) voidptr

fn C.oracle_alpm_option_set_questioncb(handle &Handle, cb CbQuestion, ctx voidptr) int

fn C.oracle_alpm_option_get_progresscb(handle &Handle) CbProgress

fn C.oracle_alpm_option_get_progresscb_ctx(handle &Handle) voidptr

fn C.oracle_alpm_option_set_progresscb(handle &Handle, cb CbProgress, ctx voidptr) int

fn C.oracle_alpm_option_get_root(handle &Handle) &u8

fn C.oracle_alpm_option_get_dbpath(handle &Handle) &u8

fn C.oracle_alpm_option_get_lockfile(handle &Handle) &u8

fn C.oracle_alpm_option_get_cachedirs(handle &Handle) &List

fn C.oracle_alpm_option_set_cachedirs(handle &Handle, cachedirs &List) int

fn C.oracle_alpm_option_add_cachedir(handle &Handle, cachedir &u8) int

fn C.oracle_alpm_option_remove_cachedir(handle &Handle, cachedir &u8) int

fn C.oracle_alpm_option_get_hookdirs(handle &Handle) &List

fn C.oracle_alpm_option_set_hookdirs(handle &Handle, hookdirs &List) int

fn C.oracle_alpm_option_add_hookdir(handle &Handle, hookdir &u8) int

fn C.oracle_alpm_option_remove_hookdir(handle &Handle, hookdir &u8) int

fn C.oracle_alpm_option_get_overwrite_files(handle &Handle) &List

fn C.oracle_alpm_option_set_overwrite_files(handle &Handle, globs &List) int

fn C.oracle_alpm_option_add_overwrite_file(handle &Handle, glob &u8) int

fn C.oracle_alpm_option_remove_overwrite_file(handle &Handle, glob &u8) int

fn C.oracle_alpm_option_get_logfile(handle &Handle) &u8

fn C.oracle_alpm_option_set_logfile(handle &Handle, logfile &u8) int

fn C.oracle_alpm_option_get_gpgdir(handle &Handle) &u8

fn C.oracle_alpm_option_set_gpgdir(handle &Handle, gpgdir &u8) int

fn C.oracle_alpm_option_get_sandboxuser(handle &Handle) &u8

fn C.oracle_alpm_option_set_sandboxuser(handle &Handle, sandboxuser &u8) int

fn C.oracle_alpm_option_get_usesyslog(handle &Handle) int

fn C.oracle_alpm_option_set_usesyslog(handle &Handle, usesyslog int) int

fn C.oracle_alpm_option_get_noupgrades(handle &Handle) &List

fn C.oracle_alpm_option_add_noupgrade(handle &Handle, path &u8) int

fn C.oracle_alpm_option_set_noupgrades(handle &Handle, noupgrade &List) int

fn C.oracle_alpm_option_remove_noupgrade(handle &Handle, path &u8) int

fn C.oracle_alpm_option_match_noupgrade(handle &Handle, path &u8) int

fn C.oracle_alpm_option_get_noextracts(handle &Handle) &List

fn C.oracle_alpm_option_add_noextract(handle &Handle, path &u8) int

fn C.oracle_alpm_option_set_noextracts(handle &Handle, noextract &List) int

fn C.oracle_alpm_option_remove_noextract(handle &Handle, path &u8) int

fn C.oracle_alpm_option_match_noextract(handle &Handle, path &u8) int

fn C.oracle_alpm_option_get_ignorepkgs(handle &Handle) &List

fn C.oracle_alpm_option_add_ignorepkg(handle &Handle, pkg &u8) int

fn C.oracle_alpm_option_set_ignorepkgs(handle &Handle, ignorepkgs &List) int

fn C.oracle_alpm_option_remove_ignorepkg(handle &Handle, pkg &u8) int

fn C.oracle_alpm_option_get_ignoregroups(handle &Handle) &List

fn C.oracle_alpm_option_add_ignoregroup(handle &Handle, grp &u8) int

fn C.oracle_alpm_option_set_ignoregroups(handle &Handle, ignoregrps &List) int

fn C.oracle_alpm_option_remove_ignoregroup(handle &Handle, grp &u8) int

fn C.oracle_alpm_option_get_assumeinstalled(handle &Handle) &List

fn C.oracle_alpm_option_add_assumeinstalled(handle &Handle, dep &Depend) int

fn C.oracle_alpm_option_set_assumeinstalled(handle &Handle, deps &List) int

fn C.oracle_alpm_option_remove_assumeinstalled(handle &Handle, dep &Depend) int

fn C.oracle_alpm_option_get_architectures(handle &Handle) &List

fn C.oracle_alpm_option_add_architecture(handle &Handle, arch &u8) int

fn C.oracle_alpm_option_set_architectures(handle &Handle, arches &List) int

fn C.oracle_alpm_option_remove_architecture(handle &Handle, arch &u8) int

fn C.oracle_alpm_option_get_checkspace(handle &Handle) int

fn C.oracle_alpm_option_set_checkspace(handle &Handle, checkspace int) int

fn C.oracle_alpm_option_get_dbext(handle &Handle) &u8

fn C.oracle_alpm_option_set_dbext(handle &Handle, dbext &u8) int

fn C.oracle_alpm_option_get_default_siglevel(handle &Handle) int

fn C.oracle_alpm_option_set_default_siglevel(handle &Handle, level int) int

fn C.oracle_alpm_option_get_local_file_siglevel(handle &Handle) int

fn C.oracle_alpm_option_set_local_file_siglevel(handle &Handle, level int) int

fn C.oracle_alpm_option_get_remote_file_siglevel(handle &Handle) int

fn C.oracle_alpm_option_set_remote_file_siglevel(handle &Handle, level int) int

fn C.oracle_alpm_option_get_disable_dl_timeout(handle &Handle) int

fn C.oracle_alpm_option_set_disable_dl_timeout(handle &Handle, disable_dl_timeout u16) int

fn C.oracle_alpm_option_get_parallel_downloads(handle &Handle) int

fn C.oracle_alpm_option_set_parallel_downloads(handle &Handle, num_streams u32) int

fn C.oracle_alpm_option_get_disable_sandbox_filesystem(handle &Handle) int

fn C.oracle_alpm_option_set_disable_sandbox_filesystem(handle &Handle, disable_sandbox_filesystem u16) int

fn C.oracle_alpm_option_set_disable_sandbox_syscalls(handle &Handle, disable_sandbox_syscalls u16) int

fn C.oracle_alpm_option_get_disable_sandbox_syscalls(handle &Handle) int

pub fn (handle &Handle) log_action(prefix string, fmt string) ! {
	if C.oracle_alpm_logaction(handle, prefix.str, fmt.str) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_logcb() CbLog {
	return C.oracle_alpm_option_get_logcb(handle)
}

pub fn (handle &Handle) option_get_logcb_ctx() voidptr {
	return C.oracle_alpm_option_get_logcb_ctx(handle)
}

pub fn (handle &Handle) option_set_logcb(cb CbLog, ctx voidptr) ! {
	if C.oracle_alpm_option_set_logcb(handle, cb, ctx) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_dlcb() CbDownload {
	return C.oracle_alpm_option_get_dlcb(handle)
}

pub fn (handle &Handle) option_get_dlcb_ctx() voidptr {
	return C.oracle_alpm_option_get_dlcb_ctx(handle)
}

pub fn (handle &Handle) option_set_dlcb(cb CbDownload, ctx voidptr) ! {
	if C.oracle_alpm_option_set_dlcb(handle, cb, ctx) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_fetchcb() CbFetch {
	return C.oracle_alpm_option_get_fetchcb(handle)
}

pub fn (handle &Handle) get_fetchcb_ctx() voidptr {
	return C.oracle_alpm_option_get_fetchcb_ctx(handle)
}

pub fn (handle &Handle) option_set_fetchcb(cb CbFetch, ctx voidptr) ! {
	if C.oracle_alpm_option_set_fetchcb(handle, cb, ctx) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_eventcb() CbEvent {
	return C.oracle_alpm_option_get_eventcb(handle)
}

pub fn (handle &Handle) option_get_eventcb_ctx() voidptr {
	return C.oracle_alpm_option_get_eventcb_ctx(handle)
}

pub fn (handle &Handle) option_set_eventcb(cb CbEvent, ctx voidptr) ! {
	if C.oracle_alpm_option_set_eventcb(handle, cb, ctx) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_questioncb() CbQuestion {
	return C.oracle_alpm_option_get_questioncb(handle)
}

pub fn (handle &Handle) option_get_questioncb_ctx() voidptr {
	return C.oracle_alpm_option_get_questioncb_ctx(handle)
}

pub fn (handle &Handle) option_set_questioncb(cb CbQuestion, ctx voidptr) ! {
	if C.oracle_alpm_option_set_questioncb(handle, cb, ctx) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_progresscb() CbProgress {
	return C.oracle_alpm_option_get_progresscb(handle)
}

pub fn (handle &Handle) option_get_progresscb_ctx() voidptr {
	return C.oracle_alpm_option_get_progresscb_ctx(handle)
}

pub fn (handle &Handle) option_set_progresscb(cb CbProgress, ctx voidptr) ! {
	if C.oracle_alpm_option_set_progresscb(handle, cb, ctx) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_root() string {
	return unsafe { C.oracle_alpm_option_get_root(handle).vstring() }
}

pub fn (handle &Handle) option_get_dbpath() string {
	return unsafe { C.oracle_alpm_option_get_dbpath(handle).vstring() }
}

pub fn (handle &Handle) option_get_lockfile() string {
	return unsafe { C.oracle_alpm_option_get_lockfile(handle).vstring() }
}

pub fn (handle &Handle) option_get_cachedirs() &List {
	return C.oracle_alpm_option_get_cachedirs(handle)
}

pub fn (handle &Handle) option_set_cachedirs(cachedirs &List) ! {
	if C.oracle_alpm_option_set_cachedirs(handle, cachedirs) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_add_cachedir(cachedir string) ! {
	if C.oracle_alpm_option_add_cachedir(handle, cachedir.str) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_remove_cachedir(cachedir string) ! {
	if C.oracle_alpm_option_remove_cachedir(handle, cachedir.str) < 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_hookdirs() ?&List {
	return C.oracle_alpm_option_get_hookdirs(handle)
}

pub fn (handle &Handle) option_set_hookdirs(hookdirs &List) ! {
	if C.oracle_alpm_option_set_hookdirs(handle, hookdirs) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_add_hookdir(hookdir string) ! {
	if C.oracle_alpm_option_add_hookdir(handle, hookdir.str) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_remove_hookdir(hookdir string) ! {
	if C.oracle_alpm_option_remove_hookdir(handle, hookdir.str) < 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_overwrite_files() &List {
	return C.oracle_alpm_option_get_overwrite_files(handle)
}

pub fn (handle &Handle) option_set_overwrite_files(globs &List) ! {
	if C.oracle_alpm_option_set_overwrite_files(handle, globs) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_add_overwrite_file(glob string) ! {
	if C.oracle_alpm_option_add_overwrite_file(handle, glob.str) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_remove_overwrite_file(glob string) ! {
	if C.oracle_alpm_option_remove_overwrite_file(handle, glob.str) < 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_logfile() string {
	return unsafe { C.oracle_alpm_option_get_logfile(handle).vstring() }
}

pub fn (handle &Handle) option_set_logfile(logfile string) ! {
	if C.oracle_alpm_option_set_logfile(handle, logfile.str) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_gpgdir() string {
	return unsafe { C.oracle_alpm_option_get_gpgdir(handle).vstring() }
}

pub fn (handle &Handle) option_set_gpgdir(gpgdir string) ! {
	if C.oracle_alpm_option_set_gpgdir(handle, gpgdir.str) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_sandboxuser() string {
	return unsafe { C.oracle_alpm_option_get_sandboxuser(handle).vstring() }
}

pub fn (handle &Handle) option_set_sandboxuser(sandboxuser string) ! {
	if C.oracle_alpm_option_set_sandboxuser(handle, sandboxuser.str) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_usesyslog() bool {
	return if C.oracle_alpm_option_get_usesyslog(handle) == 0 { false } else { true }
}

pub fn (handle &Handle) option_set_usesyslog(usesyslog int) ! {
	if C.oracle_alpm_option_set_usesyslog(handle, usesyslog) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_noupgrades() &List {
	return C.oracle_alpm_option_get_noupgrades(handle)
}

pub fn (handle &Handle) option_add_noupgrade(path string) ! {
	if C.oracle_alpm_option_add_noupgrade(handle, path.str) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_set_noupgrades(noupgrade &List) ! {
	if C.oracle_alpm_option_set_noupgrades(handle, noupgrade) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_remove_noupgrade(path string) ! {
	if C.oracle_alpm_option_remove_noupgrade(handle, path.str) < 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_match_no_upgrade(path string) bool {
	return if C.oracle_alpm_option_match_noupgrade(handle, path.str) == 0 { true } else { false }
}

pub fn (handle &Handle) option_get_no_extracts() &List {
	return C.oracle_alpm_option_get_noextracts(handle)
}

pub fn (handle &Handle) option_add_no_extract(path string) ! {
	if C.oracle_alpm_option_add_noextract(handle, path.str) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_set_no_extracts(noextract &List) ! {
	if C.oracle_alpm_option_set_noextracts(handle, noextract) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_remove_no_extract(path string) ! {
	if C.oracle_alpm_option_remove_noextract(handle, path.str) < 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_match_no_extract(path string) bool {
	return if C.oracle_alpm_option_match_noextract(handle, path.str) == 0 { true } else { false }
}

pub fn (handle &Handle) option_get_ignore_pkgs() &List {
	return C.oracle_alpm_option_get_ignorepkgs(handle)
}

pub fn (handle &Handle) option_add_ignore_pkg(pkg string) ! {
	if C.oracle_alpm_option_add_ignorepkg(handle, pkg.str) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_set_ignore_pkgs(ignorepkgs &List) ! {
	if C.oracle_alpm_option_set_ignorepkgs(handle, ignorepkgs) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_remove_ignore_pkg(pkg string) ! {
	if C.oracle_alpm_option_remove_ignorepkg(handle, pkg.str) < 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_ignore_groups() &List {
	return C.oracle_alpm_option_get_ignoregroups(handle)
}

pub fn (handle &Handle) option_add_ignore_group(grp string) ! {
	if C.oracle_alpm_option_add_ignoregroup(handle, grp.str) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_set_ignore_groups(ignoregrps &List) ! {
	if C.oracle_alpm_option_set_ignoregroups(handle, ignoregrps) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_remove_ignore_group(grp string) ! {
	if C.oracle_alpm_option_remove_ignoregroup(handle, grp.str) < 0 {
		return handle.error()
	}
}

pub fn option_get_assume_installed(handle &Handle) ?&List {
	out := C.oracle_alpm_option_get_assumeinstalled(handle)
	return if out == unsafe { nil } { none } else { out }
}

pub fn (handle &Handle) option_add_assumeinstalled(dep &Depend) ! {
	if C.oracle_alpm_option_add_assumeinstalled(handle, dep) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_set_assumeinstalled(deps &List) ! {
	if C.oracle_alpm_option_set_assumeinstalled(handle, deps) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_remove_assumeinstalled(dep &Depend) ! {
	if C.oracle_alpm_option_remove_assumeinstalled(handle, dep) < 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_architectures() ?&List {
	out := C.oracle_alpm_option_get_architectures(handle)
	return if out == unsafe { nil } { none } else { out }
}

pub fn (handle &Handle) option_add_architecture(architecture string) ! {
	if C.oracle_alpm_option_add_architecture(handle, architecture.str) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_set_architectures(arches &List) ! {
	if C.oracle_alpm_option_set_architectures(handle, arches) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_remove_architecture(architecture string) ! {
	if C.oracle_alpm_option_remove_architecture(handle, architecture.str) < 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_checkspace() bool {
	return if C.oracle_alpm_option_get_checkspace(handle) != 0 { true } else { false }
}

pub fn (handle &Handle) option_set_checkspace(checkspace int) ! {
	if C.oracle_alpm_option_set_checkspace(handle, checkspace) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_dbext() string {
	return unsafe { C.oracle_alpm_option_get_dbext(handle).vstring() }
}

pub fn (handle &Handle) option_set_dbext(dbext string) ! {
	if C.oracle_alpm_option_set_dbext(handle, dbext.str) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_default_siglevel() ?SigLevel {
	return SigLevel.from(C.oracle_alpm_option_get_default_siglevel(handle)) or { none }
}

pub fn (handle &Handle) option_set_default_siglevel(level SigLevel) ! {
	if C.oracle_alpm_option_set_default_siglevel(handle, int(level)) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_local_file_siglevel() ?SigLevel {
	return SigLevel.from(C.oracle_alpm_option_get_local_file_siglevel(handle)) or { none }
}

pub fn (handle &Handle) option_set_local_file_siglevel(level SigLevel) ! {
	if C.oracle_alpm_option_set_local_file_siglevel(handle, int(level)) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_remote_file_siglevel() ?SigLevel {
	return SigLevel.from(C.oracle_alpm_option_get_remote_file_siglevel(handle)) or { none }
}

pub fn (handle &Handle) option_set_remote_file_siglevel(level SigLevel) ! {
	if C.oracle_alpm_option_set_remote_file_siglevel(handle, int(level)) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_disable_dl_timeout() bool {
	return if C.oracle_alpm_option_get_disable_dl_timeout(handle) != 0 { true } else { false }
}

pub fn (handle &Handle) option_set_disable_dl_timeout(disable_dl_timeout u16) ! {
	if C.oracle_alpm_option_set_disable_dl_timeout(handle, disable_dl_timeout) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_parallel_downloads() int {
	return C.oracle_alpm_option_get_parallel_downloads(handle)
}

pub fn (handle &Handle) option_set_parallel_downloads(num_streams u32) ! {
	if C.oracle_alpm_option_set_parallel_downloads(handle, num_streams) != 0 {
		return handle.error()
	}
}

// the combined C symbols are not exported by the referenced libalpm build.
pub fn (handle &Handle) option_get_disable_sandbox() bool {
	return handle.option_get_disable_sandbox_filesystem() || handle.option_get_disable_sandbox_syscalls()
}

pub fn (handle &Handle) option_set_disable_sandbox(disable_sandbox u16) ! {
	handle.option_set_disable_sandbox_filesystem(disable_sandbox)!
	handle.option_set_disable_sandbox_syscalls(disable_sandbox)!
}

pub fn (handle &Handle) option_get_disable_sandbox_filesystem() bool {
	return if C.oracle_alpm_option_get_disable_sandbox_filesystem(handle) != 0 {
		true
	} else {
		false
	}
}

pub fn (handle &Handle) option_set_disable_sandbox_filesystem(disable_sandbox_filesystem u16) ! {
	if C.oracle_alpm_option_set_disable_sandbox_filesystem(handle, disable_sandbox_filesystem) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) option_get_disable_sandbox_syscalls() bool {
	return if C.oracle_alpm_option_get_disable_sandbox_syscalls(handle) != 0 { true } else { false }
}

pub fn (handle &Handle) option_set_disable_sandbox_syscalls(disable_sandbox_syscalls u16) ! {
	if C.oracle_alpm_option_set_disable_sandbox_syscalls(handle, disable_sandbox_syscalls) != 0 {
		return handle.error()
	}
}

pub enum PackageReason {
	explicit = 0
	depend   = 1
	unknown  = 2
}

pub enum PackageFrom {
	file = 1
	localdb
	syncdb
}

pub enum PkgValidation {
	unknown   = 0
	none      = 1 << 0
	md5sum    = 1 << 1
	sha256sum = 1 << 2
	signature = 1 << 3
}

fn C.oracle_alpm_pkg_load(handle &Handle, filename &u8, full int, level int, pkg &&Package) int

fn C.oracle_alpm_fetch_pkgurl(handle &Handle, urls &List, fetched &&List) int

fn C.oracle_alpm_pkg_find(haystack &List, needle &u8) &Package

fn C.oracle_alpm_pkg_free(pkg &Package) int

fn C.oracle_alpm_pkg_checkmd5sum(pkg &Package) int

fn C.oracle_alpm_pkg_compute_requiredby(pkg &Package) &List

fn C.oracle_alpm_pkg_compute_optionalfor(pkg &Package) &List

fn C.oracle_alpm_pkg_should_ignore(handle &Handle, pkg &Package) int

fn C.oracle_alpm_pkg_get_handle(pkg &Package) &Handle

fn C.oracle_alpm_pkg_get_filename(pkg &Package) &u8

fn C.oracle_alpm_pkg_get_base(pkg &Package) &u8

fn C.oracle_alpm_pkg_get_name(pkg &Package) &u8

fn C.oracle_alpm_pkg_get_version(pkg &Package) &u8

fn C.oracle_alpm_pkg_get_origin(pkg &Package) PackageFrom

fn C.oracle_alpm_pkg_get_desc(pkg &Package) &u8

fn C.oracle_alpm_pkg_get_url(pkg &Package) &u8

fn C.oracle_alpm_pkg_get_builddate(pkg &Package) Time

fn C.oracle_alpm_pkg_get_installdate(pkg &Package) Time

fn C.oracle_alpm_pkg_get_packager(pkg &Package) &u8

fn C.oracle_alpm_pkg_get_md5sum(pkg &Package) &u8

fn C.oracle_alpm_pkg_get_sha256sum(pkg &Package) &u8

fn C.oracle_alpm_pkg_get_arch(pkg &Package) &u8

fn C.oracle_alpm_pkg_get_size(pkg &Package) i64

fn C.oracle_alpm_pkg_get_isize(pkg &Package) i64

fn C.oracle_alpm_pkg_get_reason(pkg &Package) PackageReason

fn C.oracle_alpm_pkg_get_licenses(pkg &Package) &List

fn C.oracle_alpm_pkg_get_groups(pkg &Package) &List

fn C.oracle_alpm_pkg_get_depends(pkg &Package) &List

fn C.oracle_alpm_pkg_get_optdepends(pkg &Package) &List

fn C.oracle_alpm_pkg_get_checkdepends(pkg &Package) &List

fn C.oracle_alpm_pkg_get_makedepends(pkg &Package) &List

fn C.oracle_alpm_pkg_get_conflicts(pkg &Package) &List

fn C.oracle_alpm_pkg_get_provides(pkg &Package) &List

fn C.oracle_alpm_pkg_get_replaces(pkg &Package) &List

fn C.oracle_alpm_pkg_get_files(pkg &Package) &Filelist

fn C.oracle_alpm_pkg_get_backup(pkg &Package) &List

fn C.oracle_alpm_pkg_get_db(pkg &Package) &DB

fn C.oracle_alpm_pkg_get_base64_sig(pkg &Package) &u8

fn C.oracle_alpm_pkg_get_sig(pkg &Package, sig &&u8, sig_len &uint) int

fn C.oracle_alpm_pkg_get_validation(pkg &Package) PkgValidation

fn C.oracle_alpm_pkg_get_xdata(pkg &Package) &List

fn C.oracle_alpm_pkg_has_scriptlet(pkg &Package) int

fn C.oracle_alpm_pkg_download_size(newpkg &Package) i64

fn C.oracle_alpm_pkg_set_reason(pkg &Package, reason PackageReason) int

fn C.oracle_alpm_pkg_changelog_open(pkg &Package) voidptr

fn C.oracle_alpm_pkg_changelog_read(ptr voidptr, size uint, pkg &Package, fp voidptr) uint

fn C.oracle_alpm_pkg_changelog_close(pkg &Package, fp voidptr) int

fn C.oracle_alpm_pkg_mtree_open(pkg &Package) &C.Archive

fn C.oracle_alpm_pkg_mtree_next(pkg &Package, archive &C.Archive, entry &&C.Archive_entry) int

fn C.oracle_alpm_pkg_mtree_close(pkg &Package, archive &C.Archive) int

pub fn (handle &Handle) pkg_load(filename string, full int, level int) !&Package {
	mut pkg := &Package{}
	if C.oracle_alpm_pkg_load(handle, filename.str, full, level, pkg) != 0 {
		return handle.error()
	}
	return pkg
}

pub fn (handle &Handle) fetch_pkgurl(urls &List) !&List {
	// libalpm fills in the head of the output list, so it needs its address
	mut fetched := &List(unsafe { nil })
	if C.oracle_alpm_fetch_pkgurl(handle, urls, &fetched) != 0 {
		return handle.error()
	}
	return fetched
}

pub fn (haystack &List) pkg_find(needle string) ?&Package {
	pkg := C.oracle_alpm_pkg_find(haystack, needle.str)
	return if pkg == unsafe { nil } { none } else { pkg }
}

pub fn (pkg &Package) free_pkg() ! {
	if C.oracle_alpm_pkg_free(pkg) != 0 {
		return pkg.get_handle().error()
	}
}

pub fn (pkg &Package) checkmd5sum() int {
	return C.oracle_alpm_pkg_checkmd5sum(pkg)
}

pub fn pkg_vercmp(a string, b string) int {
	return C.oracle_alpm_pkg_vercmp(a.str, b.str)
}

fn C.oracle_alpm_pkg_vercmp(&u8, &u8) int

// the names of the packages that depend on this one, or that list it as an
// optional dependency: the local db answers for installed packages and every
// sync db for sync ones, as pacman's -Sii does. libalpm strdups the name
// list; every name is copied before the list and its strings are freed,
// since a V string from .vstring() points into memory this call frees
pub fn (pkg &Package) compute_required_by() []string {
	res := C.oracle_alpm_pkg_compute_requiredby(pkg)
	mut out := []string{}
	for cur := res; cur != unsafe { nil }; cur = cur.next {
		data := unsafe { &u8(cur.data) }
		if data != unsafe { nil } {
			out << unsafe { tos_clone(data) }
		}
	}
	defer {
		res.free_inner(fn (p voidptr) {
			unsafe { C.free(p) }
		})
		res.free()
	}
	return out
}

pub fn (pkg &Package) compute_optional_for() []string {
	res := C.oracle_alpm_pkg_compute_optionalfor(pkg)
	mut out := []string{}
	for cur := res; cur != unsafe { nil }; cur = cur.next {
		data := unsafe { &u8(cur.data) }
		if data != unsafe { nil } {
			out << unsafe { tos_clone(data) }
		}
	}
	defer {
		res.free_inner(fn (p voidptr) {
			unsafe { C.free(p) }
		})
		res.free()
	}
	return out
}

pub fn (handle &Handle) pkg_should_ignore(pkg &Package) int {
	return C.oracle_alpm_pkg_should_ignore(handle, pkg)
}

pub fn (pkg &Package) get_handle() &Handle {
	return C.oracle_alpm_pkg_get_handle(pkg)
}

@[inline]
fn cstring_to_vstring_or_none(s &u8) string {
	return if s == unsafe { nil } { '' } else { unsafe { cstring_to_vstring(s) } }
}

pub fn (pkg &Package) get_filename() string {
	return cstring_to_vstring_or_none(C.oracle_alpm_pkg_get_filename(pkg))
}

pub fn (pkg &Package) get_base() string {
	return cstring_to_vstring_or_none(C.oracle_alpm_pkg_get_base(pkg))
}

pub fn (pkg &Package) get_name() string {
	return cstring_to_vstring_or_none(C.oracle_alpm_pkg_get_name(pkg))
}

pub fn (pkg &Package) get_version() string {
	return cstring_to_vstring_or_none(C.oracle_alpm_pkg_get_version(pkg))
}

pub fn (pkg &Package) get_origin() PackageFrom {
	return C.oracle_alpm_pkg_get_origin(pkg)
}

pub fn (pkg &Package) get_desc() string {
	return cstring_to_vstring_or_none(C.oracle_alpm_pkg_get_desc(pkg))
}

pub fn (pkg &Package) get_url() string {
	return cstring_to_vstring_or_none(C.oracle_alpm_pkg_get_url(pkg))
}

pub fn (pkg &Package) get_build_date() Time {
	return C.oracle_alpm_pkg_get_builddate(pkg)
}

pub fn (pkg &Package) get_install_date() Time {
	return C.oracle_alpm_pkg_get_installdate(pkg)
}

pub fn (pkg &Package) get_packager() string {
	return cstring_to_vstring_or_none(C.oracle_alpm_pkg_get_packager(pkg))
}

pub fn (pkg &Package) get_md5_sum() string {
	return cstring_to_vstring_or_none(C.oracle_alpm_pkg_get_md5sum(pkg))
}

pub fn (pkg &Package) get_sha256_sum() string {
	return cstring_to_vstring_or_none(C.oracle_alpm_pkg_get_sha256sum(pkg))
}

pub fn (pkg &Package) get_arch() string {
	return cstring_to_vstring_or_none(C.oracle_alpm_pkg_get_arch(pkg))
}

pub fn (pkg &Package) get_size() i64 {
	return C.oracle_alpm_pkg_get_size(pkg)
}

pub fn (pkg &Package) get_isize() i64 {
	return C.oracle_alpm_pkg_get_isize(pkg)
}

pub fn (pkg &Package) get_reason() PackageReason {
	return C.oracle_alpm_pkg_get_reason(pkg)
}

pub fn (pkg &Package) get_licenses() &List {
	return C.oracle_alpm_pkg_get_licenses(pkg)
}

pub fn (pkg &Package) get_groups() &List {
	return C.oracle_alpm_pkg_get_groups(pkg)
}

pub fn (pkg &Package) get_depends() &List {
	return C.oracle_alpm_pkg_get_depends(pkg)
}

pub fn (pkg &Package) get_opt_depends() &List {
	return C.oracle_alpm_pkg_get_optdepends(pkg)
}

pub fn (pkg &Package) get_check_depends() &List {
	return C.oracle_alpm_pkg_get_checkdepends(pkg)
}

pub fn (pkg &Package) get_make_depends() &List {
	return C.oracle_alpm_pkg_get_makedepends(pkg)
}

pub fn (pkg &Package) get_conflicts() &List {
	return C.oracle_alpm_pkg_get_conflicts(pkg)
}

pub fn (pkg &Package) get_provides() &List {
	return C.oracle_alpm_pkg_get_provides(pkg)
}

pub fn (pkg &Package) get_replaces() &List {
	return C.oracle_alpm_pkg_get_replaces(pkg)
}

pub fn (pkg &Package) get_files() &Filelist {
	return C.oracle_alpm_pkg_get_files(pkg)
}

pub fn (pkg &Package) get_backup() &List {
	return C.oracle_alpm_pkg_get_backup(pkg)
}

pub fn (pkg &Package) get_db() !&DB {
	db := C.oracle_alpm_pkg_get_db(pkg)
	return if db == unsafe { nil } { error('db is NULL') } else { db }
}

pub fn (pkg &Package) get_base64_sig() string {
	return cstring_to_vstring_or_none(C.oracle_alpm_pkg_get_base64_sig(pkg))
}

pub fn (pkg &Package) get_sig(sig_len &uint) !&u8 {
	mut sig := &u8(unsafe { nil })
	if C.oracle_alpm_pkg_get_sig(pkg, sig, sig_len) != 0 {
		return pkg.get_handle().error()
	}
	return sig
}

pub fn (pkg &Package) get_validation() PkgValidation {
	return C.oracle_alpm_pkg_get_validation(pkg)
}

pub fn (pkg &Package) get_xdata() &List {
	return C.oracle_alpm_pkg_get_xdata(pkg)
}

pub fn (pkg &Package) has_scriptlet() bool {
	return if C.oracle_alpm_pkg_has_scriptlet(pkg) == 1 { true } else { false }
}

pub fn (newpkg &Package) download_size() i64 {
	return C.oracle_alpm_pkg_download_size(newpkg)
}

pub fn (pkg &Package) set_reason(reason PackageReason) ! {
	if C.oracle_alpm_pkg_set_reason(pkg, reason) != 0 {
		return pkg.get_handle().error()
	}
}

pub fn (pkg &Package) changelog_open() voidptr {
	return C.oracle_alpm_pkg_changelog_open(pkg)
}

pub fn (pkg &Package) changelog_read(ptr voidptr, size uint, fp voidptr) uint {
	return C.oracle_alpm_pkg_changelog_read(ptr, size, pkg, fp)
}

pub fn (pkg &Package) changelog_close(fp voidptr) ! {
	if C.oracle_alpm_pkg_changelog_close(pkg, fp) != 0 {
		return pkg.get_handle().error()
	}
}

pub fn (pkg &Package) mtree_open() &C.Archive {
	return C.oracle_alpm_pkg_mtree_open(pkg)
}

// the legacy wrapper advances but cannot propagate its pointer output.
// mtree_step returns true for an entry, false for EOF, and preserves read errors.
pub fn (pkg &Package) mtree_step(archive &C.Archive, entry &&C.Archive_entry) !bool {
	if pkg == unsafe { nil } || archive == unsafe { nil } || entry == unsafe { nil } {
		return error('mtree_step requires a package, archive and entry output')
	}
	status := C.oracle_alpm_pkg_mtree_next(pkg, archive, entry)
	if status == 0 { return true }
	if status == 1 { return false }
	message := C.archive_error_string(archive)
	if message != unsafe { nil } {
		text := unsafe { tos_clone(&u8(message)) }
		if text != '' { return error(text) }
	}
	return error('mtree read failed with status ${status}')
}

pub fn (pkg &Package) mtree_next(archive &C.Archive, entry &C.Archive_entry) ! {
	if C.oracle_alpm_pkg_mtree_next(pkg, archive, &entry) != 0 {
		return pkg.get_handle().error()
	}
}

pub fn (pkg &Package) mtree_close(archive &C.Archive) ! {
	if C.oracle_alpm_pkg_mtree_close(pkg, archive) != 0 {
		return pkg.get_handle().error()
	}
}

@[flag]
pub enum TransFlag {
	no_deps       = 0
	no_save       = 2
	no_depversion = 3
	cascade       = 4
	recurse       = 5
	db_only       = 6
	no_hooks      = 7
	all_deps      = 8
	download_only = 9
	no_scriptlet  = 10
	no_conflicts  = 11
	needed        = 13
	all_explicit  = 14
	unneeded      = 15
	recurse_all   = 16
	nolock        = 17
}

pub const trans_flag_0 = TransFlag.zero()

fn C.oracle_alpm_trans_get_flags(handle &Handle) int

fn C.oracle_alpm_trans_get_add(handle &Handle) &List

fn C.oracle_alpm_trans_get_remove(handle &Handle) &List

fn C.oracle_alpm_trans_init(handle &Handle, flags int) int

fn C.oracle_alpm_trans_prepare(handle &Handle, data &&List) int

fn C.oracle_alpm_trans_commit(handle &Handle, data &&List) int

fn C.oracle_alpm_trans_interrupt(handle &Handle) int

fn C.oracle_alpm_trans_release(handle &Handle) int

fn C.oracle_alpm_sync_sysupgrade(handle &Handle, enable_downgrade int) int

fn C.oracle_alpm_add_pkg(handle &Handle, pkg &Package) int

fn C.oracle_alpm_remove_pkg(handle &Handle, pkg &Package) int

fn C.oracle_alpm_sync_get_new_version(pkg &Package, dbs_sync &List) &Package

fn C.oracle_alpm_unlock(handle &Handle) int

pub fn (handle &Handle) trans_get_flags() TransFlag {
	return unsafe { TransFlag(C.oracle_alpm_trans_get_flags(handle)) }
}

pub fn (handle &Handle) trans_get_add() &List {
	return C.oracle_alpm_trans_get_add(handle)
}

pub fn (handle &Handle) trans_get_remove() &List {
	return C.oracle_alpm_trans_get_remove(handle)
}

pub fn (handle &Handle) trans_init(flags TransFlag) ! {
	if C.oracle_alpm_trans_init(handle, int(flags)) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) trans_prepare() !&List {
	mut data := &List(unsafe { nil })
	if C.oracle_alpm_trans_prepare(handle, &data) != 0 {
		return handle.error()
	}
	return data
}

// DepProblem is one dependency that a failed prepare found broken: the package
// that needs it, the dependency itself, and the package whose removal or
// replacement breaks it
pub struct DepProblem {
pub:
	target  string
	depend  string
	causing string
}

// trans_prepare_problems is trans_prepare, except that a failure also returns
// the dependency problems libalpm found, which pacman lists when it refuses
// trans_prepare_problems explains a failed prepare, reading the error data
// the way libalpm's docs define it: the payload type follows the errno, and
// is alpm_depmissing_t for unsatisfied_deps, alpm_conflict_t for
// conflicting_deps, a package for pkg_invalid and a plain string otherwise
pub fn (handle &Handle) trans_prepare_problems() ([]DepProblem, ?IError) {
	mut data := &List(unsafe { nil })
	if C.oracle_alpm_trans_prepare(handle, &data) == 0 {
		return []DepProblem{}, none
	}
	kind := handle.errno()
	mut problems := []DepProblem{}
	if kind == .unsatisfied_deps {
		mut cur := data
		for cur != unsafe { nil } {
			if cur.data != unsafe { nil } {
				miss := unsafe { &DepMissing(cur.data) }
				depend := if miss.depend != unsafe { nil } {
					miss.depend.compute_string()
				} else {
					''
				}
				problems << DepProblem{
					target:  cstring_to_vstring_or_none(miss.target)
					depend:  depend
					causing: cstring_to_vstring_or_none(miss.causingpkg)
				}
				miss.free()
			}
			cur = cur.next
		}
	} else if kind == .conflicting_deps {
		mut cur := data
		for cur != unsafe { nil } {
			if cur.data != unsafe { nil } {
				conflict := unsafe { &Conflict(cur.data) }
				p1 := if conflict.package1 != unsafe { nil } {
					conflict.package1.get_name()
				} else {
					''
				}
				p2 := if conflict.package2 != unsafe { nil } {
					conflict.package2.get_name()
				} else {
					''
				}
				reason := if conflict.reason != unsafe { nil } {
					conflict.reason.compute_string()
				} else {
					''
				}
				problems << DepProblem{
					target:  p1
					depend:  reason
					causing: p2
				}
				conflict.free()
			}
			cur = cur.next
		}
	} else if kind == .pkg_invalid {
		mut cur := data
		for cur != unsafe { nil } {
			if cur.data != unsafe { nil } {
				pkg := unsafe { &Package(cur.data) }
				problems << DepProblem{
					target:  pkg.get_name()
					depend:  pkg.get_filename()
					causing: ''
				}
				pkg.free_pkg() or {}
			}
			cur = cur.next
		}
	} else {
		// trans_dup_target and friends come as plain strings
		mut cur := data
		for cur != unsafe { nil } {
			if cur.data != unsafe { nil } {
				problems << DepProblem{
					target:  cstring_to_vstring_or_none(&u8(cur.data))
					depend:  ''
					causing: ''
				}
			}
			cur = cur.next
		}
		data.free_inner(C.free)
	}
	data.free()
	// package getters used above may reset the handle errno while copying data.
	return problems, kind.ierror()
}

pub fn (handle &Handle) trans_commit() !&List {
	mut data := &List(unsafe { nil })
	if C.oracle_alpm_trans_commit(handle, &data) != 0 {
		return handle.error()
	}
	return data
}

pub fn (handle &Handle) trans_interrupt() ! {
	if C.oracle_alpm_trans_interrupt(handle) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) trans_release() ! {
	if C.oracle_alpm_trans_release(handle) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) sync_sysupgrade(enable_downgrade bool) ! {
	if C.oracle_alpm_sync_sysupgrade(handle, int(enable_downgrade)) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) add_pkg(pkg &Package) ! {
	if C.oracle_alpm_add_pkg(handle, pkg) != 0 {
		return handle.error()
	}
}

pub fn (handle &Handle) remove_pkg(pkg &Package) ! {
	if C.oracle_alpm_remove_pkg(handle, pkg) != 0 {
		return handle.error()
	}
}

pub fn (dbs_sync &List) sync_get_new_version(pkg &Package) &Package {
	return C.oracle_alpm_sync_get_new_version(pkg, dbs_sync)
}

pub fn compute_md5sum(filename string) ?string {
	data := C.oracle_alpm_compute_md5sum(filename.str)
	if data == unsafe { nil } { return none }
	defer { C.free(data) }
	return unsafe { cstring_to_vstring(data) }
}

pub fn compute_sha256sum(filename string) ?string {
	data := C.oracle_alpm_compute_sha256sum(filename.str)
	if data == unsafe { nil } { return none }
	defer { C.free(data) }
	return unsafe { cstring_to_vstring(data) }
}

fn C.oracle_alpm_compute_md5sum(&u8) &u8
fn C.oracle_alpm_compute_sha256sum(&u8) &u8

pub fn (handle &Handle) unlock() ! {
	if handle.unlock_async() != 0 {
		return handle.error()
	}
}

// status only: the signal path cannot allocate a V error or run callbacks.
pub fn (handle &Handle) unlock_async() int {
	return C.oracle_alpm_unlock(handle)
}

// bit positions, as for SigLevel
@[flag]
pub enum Caps {
	nls        = 0
	downloader = 1
	signatures = 2
}

fn C.oracle_alpm_version() &u8

fn C.oracle_alpm_capabilities() int

fn C.oracle_alpm_sandbox_setup_child(handle &Handle, sandboxuser &u8, sandbox_path &u8, restrict_syscalls bool) int

pub fn version() string {
	return unsafe { C.oracle_alpm_version().vstring() }
}

pub fn capabilities() Caps {
	return unsafe { Caps(C.oracle_alpm_capabilities()) }
}

pub fn (handle &Handle) sandbox_setup_child(sandboxuser string, sandbox_path string, restrict_syscalls bool) ! {
	if C.oracle_alpm_sandbox_setup_child(handle, sandboxuser.str, sandbox_path.str, restrict_syscalls) != 0 {
		return handle.error()
	}
}

// helpers built on the bindings above: finding packages by name, walking the
// dependency graph and reading the file list

// strip_db_prefix removes a db prefix from a target, the way pacman accepts
// 'local/patchelf' or 'system/bash'
pub fn (handle &Handle) strip_db_prefix(target string) string {
	if target.starts_with('local/') && target.len > 6 {
		return target[6..]
	}
	dbs := handle.get_syncdbs() or { return target }
	for db in dbs.dbs() {
		prefix := db.get_name() + '/'
		if target.starts_with(prefix) && target.len > prefix.len {
			return target[prefix.len..]
		}
	}
	return target
}

// find_local_pkg looks a package up by name in the local db
pub fn (handle &Handle) find_local_pkg(name string) ?&Package {
	mut localdb := handle.get_localdb() or { return none }
	mut pkgcache := localdb.get_pkgcache() or { return none }
	return pkgcache.pkg_find(name)
}

// resolve_dep finds what satisfies a dependency string. the installed package
// wins, so a tree reflects what is actually on the system, and the sync dbs
// answer for everything else
pub fn (handle &Handle) resolve_dep(installed &List, sync_dbs &List, depstring string) ?&Package {
	if pkg := installed.find_satisfier(depstring) {
		return pkg
	}
	return handle.find_dbs_satisfier(sync_dbs, depstring)
}

// outdated_deps walks the dependency closure of pkg against the sync dbs and
// returns the sync versions of installed packages that are older than the
// closure needs. only those are returned, so this is not a full upgrade
pub fn (handle &Handle) outdated_deps(sync_dbs &List, pkg &Package) []&Package {
	mut out := []&Package{}
	mut seen := map[string]bool{}
	seen[pkg.get_name()] = true
	mut queue := []&Package{}
	queue << pkg
	mut i := 0
	for i < queue.len {
		current := queue[i]
		i++
		for dep in current.get_depends().depends() {
			cand := handle.find_dbs_satisfier(sync_dbs, dep.compute_string()) or { continue }
			name := cand.get_name()
			if seen[name] {
				continue
			}
			seen[name] = true
			if installed := handle.find_local_pkg(name) {
				if pkg_vercmp(installed.get_version(), cand.get_version()) < 0 {
					out << cand
				}
			}
			queue << cand
		}
	}
	return out
}

// is_unrequired is pacman's -Qdt filter: installed as a dependency, required
// by nothing and not an optional dependency of anything
pub fn (pkg &Package) is_unrequired() bool {
	return pkg.get_reason() == .depend && pkg.compute_required_by().len == 0
		&& pkg.compute_optional_for().len == 0
}

// names returns the paths in a file list
pub fn (filelist &Filelist) names() []string {
	mut out := []string{cap: int(filelist.count)}
	for i in 0 .. int(filelist.count) {
		out << unsafe { filelist.files[i].name.vstring() }
	}
	return out
}

// unneeded_closure extends a set of orphans to everything that becomes
// unneeded once they are gone. a dependency is unneeded when every package
// that requires it, and every package that optionally requires it, is going
// away too. the set is grown to a fixpoint, so one removal is enough
pub fn (handle &Handle) unneeded_closure(seed []&Package) []&Package {
	mut localdb := handle.get_localdb() or { return seed }
	mut pkgcache := localdb.get_pkgcache() or { return seed }
	installed := pkgcache.pkgs()

	mut removed := map[string]bool{}
	mut out := []&Package{}
	for p in seed {
		removed[p.get_name()] = true
		out << p
	}
	mut changed := true
	for changed {
		changed = false
		for p in installed {
			name := p.get_name()
			if removed[name] || p.get_reason() != .depend {
				continue
			}
			required := p.compute_required_by()
			optional := p.compute_optional_for()
			mut kept := false
			for r in required {
				if !removed[r] {
					kept = true
					break
				}
			}
			for o in optional {
				if !removed[o] {
					kept = true
					break
				}
			}
			if !kept {
				removed[name] = true
				out << p
				changed = true
			}
		}
	}
	return out
}

// a failed literal match can still be satisfied by one of the package's provisions.
pub fn (pkg &Package) satisfies(dep &Depend) bool {
	packages := unsafe { (&List(nil)).add(pkg) }
	defer { packages.free() }
	return C.oracle_alpm_find_satisfier(packages, dep.compute_string().str) != unsafe { nil }
}

// sync_package finds a package by name in the sync dbs
fn sync_package(sync_dbs &List, name string) ?&Package {
	mut dbs := unsafe { sync_dbs }
	for db in dbs.dbs() {
		if p := db.get_pkg(name) {
			return p
		}
	}
	return none
}

// dep_still_met reports whether a dependency of a package that is about to
// be installed holds after the upgrades. only an installed provider that is
// itself being upgraded can break it
fn dep_still_met(pkgcache &List, new_ver map[string]&Package, dep &Depend) bool {
	sat := pkgcache.find_satisfier(dep.compute_string()) or { return true }
	provider := new_ver[sat.get_name()] or { return true }
	return provider.satisfies(dep)
}

// broken_dependents returns the sync packages that have to go along with an
// upgrade. an installed package whose dependency is met by a package being
// upgraded, but not by the new version of it, is upgraded to its sync version.
// that version must be satisfied by the new versions, or the upgrade is
// refused, since nothing sensible can be done with it
pub fn (handle &Handle) broken_dependents(upgrades []&Package, sync_dbs &List) ![]&Package {
	mut localdb := handle.get_localdb()!
	mut pkgcache := localdb.get_pkgcache() or { return error('failed to get pkgcache') }
	installed := pkgcache.pkgs()

	mut new_ver := map[string]&Package{}
	for p in upgrades {
		new_ver[p.get_name()] = p
	}
	mut extra := []&Package{}
	mut changed := true
	for changed {
		changed = false
		for pkg in installed {
			name := pkg.get_name()
			if name in new_ver {
				continue
			}
			for dep in pkg.get_depends().depends() {
				sat := pkgcache.find_satisfier(dep.compute_string()) or { continue }
				provider := new_ver[sat.get_name()] or { continue }
				if provider.satisfies(dep) {
					continue
				}
				replacement := sync_package(sync_dbs, name) or {
					return error('${name} needs ${dep.compute_string()}, which the upgrade replaces with ${provider.get_name()} ${provider.get_version()}, and the repos have no ${name} to upgrade with')
				}
				for d in replacement.get_depends().depends() {
					if !dep_still_met(pkgcache, new_ver, d) {
						return error('the repo version of ${name} needs ${d.compute_string()}, which the upgrade does not provide')
					}
				}
				new_ver[name] = replacement
				extra << replacement
				changed = true
				break
			}
		}
	}
	return extra
}
