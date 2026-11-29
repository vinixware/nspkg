module nspkg

#flag -lalpm
#include <alpm.h>

// every flag enum against libalpm's own constants. a @[flag] value is a bit
// position: a mask written there builds fine but hands libalpm other bits.
// SigLevel once did, and libalpm got 6 for package | package_optional |
// database | database_optional, so no signature was ever checked

fn test_siglevel() {
	assert int(SigLevel.package) == C.ALPM_SIG_PACKAGE
	assert int(SigLevel.package_optional) == C.ALPM_SIG_PACKAGE_OPTIONAL
	assert int(SigLevel.package_marginal_ok) == C.ALPM_SIG_PACKAGE_MARGINAL_OK
	assert int(SigLevel.package_unknown_ok) == C.ALPM_SIG_PACKAGE_UNKNOWN_OK
	assert int(SigLevel.database) == C.ALPM_SIG_DATABASE
	assert int(SigLevel.database_optional) == C.ALPM_SIG_DATABASE_OPTIONAL
	assert int(SigLevel.database_marginal_ok) == C.ALPM_SIG_DATABASE_MARGINAL_OK
	assert int(SigLevel.database_unknown_ok) == C.ALPM_SIG_DATABASE_UNKNOWN_OK
	assert int(SigLevel.use_default) == C.ALPM_SIG_USE_DEFAULT
	// a level made of several bits, and one read back from libalpm
	level := SigLevel.package | .package_optional | .database | .database_optional
	assert int(level) == 3075
	back := SigLevel.from(3075) or { panic(err) }
	assert back == level
}

fn test_db_usage() {
	assert int(DBUsage.sync) == C.ALPM_DB_USAGE_SYNC
	assert int(DBUsage.search) == C.ALPM_DB_USAGE_SEARCH
	assert int(DBUsage.install) == C.ALPM_DB_USAGE_INSTALL
	assert int(DBUsage.upgrade) == C.ALPM_DB_USAGE_UPGRADE
	assert int(db_usage_all) == C.ALPM_DB_USAGE_ALL
}

fn test_log_level() {
	assert int(LogLevel.error) == C.ALPM_LOG_ERROR
	assert int(LogLevel.warning) == C.ALPM_LOG_WARNING
	assert int(LogLevel.debug) == C.ALPM_LOG_DEBUG
	assert int(LogLevel.function) == C.ALPM_LOG_FUNCTION
}

fn test_caps() {
	assert int(Caps.nls) == C.ALPM_CAPABILITY_NLS
	assert int(Caps.downloader) == C.ALPM_CAPABILITY_DOWNLOADER
	assert int(Caps.signatures) == C.ALPM_CAPABILITY_SIGNATURES
}

fn test_trans_flag() {
	assert int(TransFlag.no_deps) == C.ALPM_TRANS_FLAG_NODEPS
	assert int(TransFlag.no_save) == C.ALPM_TRANS_FLAG_NOSAVE
	assert int(TransFlag.no_depversion) == C.ALPM_TRANS_FLAG_NODEPVERSION
	assert int(TransFlag.cascade) == C.ALPM_TRANS_FLAG_CASCADE
	assert int(TransFlag.recurse) == C.ALPM_TRANS_FLAG_RECURSE
	assert int(TransFlag.db_only) == C.ALPM_TRANS_FLAG_DBONLY
	assert int(TransFlag.no_hooks) == C.ALPM_TRANS_FLAG_NOHOOKS
	assert int(TransFlag.all_deps) == C.ALPM_TRANS_FLAG_ALLDEPS
	assert int(TransFlag.download_only) == C.ALPM_TRANS_FLAG_DOWNLOADONLY
	assert int(TransFlag.no_scriptlet) == C.ALPM_TRANS_FLAG_NOSCRIPTLET
	assert int(TransFlag.no_conflicts) == C.ALPM_TRANS_FLAG_NOCONFLICTS
	assert int(TransFlag.needed) == C.ALPM_TRANS_FLAG_NEEDED
	assert int(TransFlag.all_explicit) == C.ALPM_TRANS_FLAG_ALLEXPLICIT
	assert int(TransFlag.unneeded) == C.ALPM_TRANS_FLAG_UNNEEDED
	assert int(TransFlag.recurse_all) == C.ALPM_TRANS_FLAG_RECURSEALL
	assert int(TransFlag.nolock) == C.ALPM_TRANS_FLAG_NOLOCK
}
