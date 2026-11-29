module coracle

import nspkg as facade
import nspkg.engine
import nspkg.tests.archivefixtures
import nspkg.tests.localefixtures
import os

#include <locale.h>
#include <libintl.h>
#include "@DIR/../reference_log.h"

fn C.setlocale(i32, &char) &char
fn C.bindtextdomain(const_domain &char, const_directory &char) &char

type LocaleLogReceiver = fn (voidptr, u32, &u8)

fn C.v_alpm_reference_log_install(voidptr, LocaleLogReceiver, voidptr) voidptr
fn C.v_alpm_reference_log_remove(voidptr, voidptr)

struct LocaleWarnings {
mut:
	lines []string
}

fn locale_reference_warning(context voidptr, level u32, message &u8) {
	if level != 2 { return }
	mut warnings := unsafe { &LocaleWarnings(context) }
	warnings.lines << unsafe { tos_clone(message) }
}

fn locale_public_warning(context voidptr, level facade.LogLevel, message &u8) {
	locale_reference_warning(context, u32(level), message)
}

fn compare_localized_group_warning(reference &Handle, public &facade.Handle) !string {
	mut expected := LocaleWarnings{}
	mut actual := LocaleWarnings{}
	adapter := C.v_alpm_reference_log_install(reference, locale_reference_warning, &expected)
	defer { C.v_alpm_reference_log_remove(reference, adapter) }
	public.option_set_logcb_line(locale_public_warning, &actual)!
	defer { public.option_set_logcb_line(unsafe { nil }, unsafe { nil }) or { eprintln(err) } }
	reference.trans_init(.needed | .nolock)!
	defer { reference.trans_release() or { eprintln(err) } }
	public.trans_init(.needed | .nolock)!
	defer { public.trans_release() or { eprintln(err) } }
	dbs := reference.get_syncdbs()!
	public_dbs := public.get_syncdbs()!
	packages := dbs.find_group_pkgs('tools')
	defer { packages.free() }
	public_packages := public_dbs.find_group_pkgs('tools')
	defer { public_packages.free() }
	assert packages.count() == 0 && public_packages.count() == 0
	assert actual.lines == expected.lines
	assert expected.lines.len == 1
	return expected.lines[0]
}

fn locale_reference_metadata(context voidptr, level u32, message &u8) {
	text := unsafe { tos_clone(message) }
	if level != 2 && !(level == 4 && text.starts_with('unknown database file: ')) { return }
	mut events := unsafe { &LocaleWarnings(context) }
	events.lines << '${level}:${text}'
}

fn locale_public_metadata(context voidptr, level facade.LogLevel, message &u8) {
	locale_reference_metadata(context, u32(level), message)
}

fn compare_localized_metadata(root string, catalog string) ![]string {
	os.mkdir_all(os.join_path(root, 'sync'))!
	archivefixtures.write(os.join_path(root, 'sync', 'core.db'), [
		archivefixtures.Entry{ name: 'pkg-1-1/desc', text: '%NAME%\npkg\n\n%VERSION%\n1-1\n\n' },
		archivefixtures.Entry{ name: 'pkg-1-1', text: '' },
		archivefixtures.Entry{ name: 'pkg-1-1/mystery', text: '' },
	], false)!
	reference := initialize('/', root)!
	defer { reference.release() or { eprintln(err) } }
	public := facade.initialize('/', root)!
	defer { public.release() or { eprintln(err) } }
	db := reference.register_syncdb('core', 0)!
	public_db := public.register_syncdb('core', 0)!
	C.bindtextdomain(c'libalpm', unsafe { &char(catalog.str) })
	mut expected := LocaleWarnings{}
	mut actual := LocaleWarnings{}
	adapter := C.v_alpm_reference_log_install(reference, locale_reference_metadata, &expected)
	defer { C.v_alpm_reference_log_remove(reference, adapter) }
	public.option_set_logcb_line(locale_public_metadata, &actual)!
	defer { public.option_set_logcb_line(unsafe { nil }, unsafe { nil }) or { eprintln(err) } }
	assert db.get_pkgcache() != none
	assert public_db.get_pkgcache() != none
	assert actual.lines == expected.lines
	assert expected.lines.len == 2
	// be_sync.c translates the warning and keeps the matching debug format literal.
	assert expected.lines[1] == '4:unknown database file: mystery\n'
	return expected.lines.clone()
}

fn test_error_messages_use_the_source_domain_locale_and_catalog() ! {
	assert int(facade.capabilities()) == int(capabilities())
	base := os.join_path(os.vtmp_dir(), 'alpm-locale-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	previous_locale := unsafe { tos_clone(C.setlocale(C.LC_ALL, nil)) }
	previous_domain := unsafe { tos_clone(C.bindtextdomain(c'libalpm', nil)) }
	previous_language := os.getenv_opt('LANGUAGE')
	defer {
		C.setlocale(C.LC_ALL, unsafe { &char(previous_locale.str) })
		C.bindtextdomain(c'libalpm', unsafe { &char(previous_domain.str) })
		if language := previous_language {
			os.setenv('LANGUAGE', language, true)
		} else {
			os.unsetenv('LANGUAGE')
		}
	}
	assert C.setlocale(C.LC_ALL, c'C') != unsafe { nil }
	os.mkdir_all(os.join_path(base, 'local', 'pkg-1-1'))!
	os.mkdir_all(os.join_path(base, 'sync'))!
	os.write_file(os.join_path(base, 'local', 'ALPM_DB_VERSION'), '9\n')!
	desc := '%NAME%\npkg\n\n%VERSION%\n1-1\n\n%GROUPS%\ntools\n\n'
	os.write_file(os.join_path(base, 'local', 'pkg-1-1', 'desc'), desc)!
	archivefixtures.write(os.join_path(base, 'sync', 'core.db'), [
		archivefixtures.Entry{ name: 'pkg-1-1/desc', text: desc },
	], false)!
	C.bindtextdomain(c'libalpm', unsafe { &char(base.str) })
	public := facade.initialize('/', base)!
	defer { public.release() or { eprintln(err) } }
	assert unsafe { tos_clone(C.bindtextdomain(c'libalpm', nil)) } == '/usr/share/locale'
	reference := initialize('/', base)!
	defer { reference.release() or { eprintln(err) } }
	public.register_syncdb('core', 0)!
	reference.register_syncdb('core', 0)!
	mut english := map[int]string{}
	mut messages := map[string]string{}
	mut codes := []int{}
	for code in -1 .. int(Errno.missing_capability_signatures) + 2 { codes << code }
	codes << 1000
	for code in codes {
		message := unsafe { Errno(code) }.strerror()
		english[code] = message
		messages[message] = 'zz: ✓ ' + message
	}
	messages['%s-%s is up to date -- skipping\n'] = 'zz: ✓ version %2$s / name %1$s\n'
	messages['unknown database file: %s\n'] = 'zz: ✓ database file %s\n'
	localefixtures.write(os.join_path(base, 'catalog', 'zz', 'LC_MESSAGES', 'libalpm.mo'), messages)!
	catalog := os.join_path(base, 'catalog')
	C.bindtextdomain(c'libalpm', unsafe { &char(catalog.str) })
	assert os.setenv('LANGUAGE', 'zz', true) == 0
	mut checked_locales := 0
	for locale in ['C', 'C.UTF-8', 'en_US.UTF-8', 'en_GB.UTF-8'] {
		if C.setlocale(C.LC_ALL, unsafe { &char(locale.str) }) == unsafe { nil } { continue }
		checked_locales++
		metadata := compare_localized_metadata(os.join_path(base, 'metadata', locale), catalog)!
		warning := compare_localized_group_warning(reference, public)!
		if locale == 'C' {
			assert warning == 'pkg-1-1 is up to date -- skipping\n'
			assert metadata[0] == '2:unknown database file: pkg-1-1\n'
		} else if locale.starts_with('en_') {
			assert warning == 'zz: ✓ version 1-1 / name pkg\n'
			assert metadata[0] == '2:zz: ✓ database file pkg-1-1\n'
		}
		if _ := reference.register_syncdb('', 0) {
			assert false
		}
		if _ := public.register_syncdb('', 0) {
			assert false
		}
		for code in codes {
			expected := unsafe { Errno(code) }.strerror()
			actual := unsafe { facade.Errno(code) }.strerror()
			core := unsafe { engine.Errno(code) }.strerror()
			assert actual == expected && core == expected, '${locale}/${code}: ${actual} != ${expected}'
			assert expected in [english[code], messages[english[code]]], '${locale}/${code}'
			assert int(reference.errno()) == int(Errno.wrong_args)
			assert int(public.errno()) == int(facade.Errno.wrong_args)
		}
		assert public.error().msg() == reference.error().msg(), locale
		if locale == 'C' {
			assert public.errno().strerror() == english[int(Errno.wrong_args)]
		} else if locale.starts_with('en_') {
			assert public.errno().strerror() == messages[english[int(Errno.wrong_args)]]
		}
	}
	assert checked_locales > 0
}
