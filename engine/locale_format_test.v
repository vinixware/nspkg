module engine

import nspkg.tests.localefixtures
import os

#include <locale.h>

struct LocaleActionTrace {
mut:
	lines []string
}

fn locale_action_error(context voidptr, level LogLevel, message string) {
	if level != .error { return }
	mut trace := unsafe { &LocaleActionTrace(context) }
	trace.lines << message
}

fn test_localized_formats_match_printf_types_and_argument_reordering() {
	mut output := []u8{len: 4096}
	values := [MessageValue('entry'), int(-7), u32(9), i64(-1099511627776), u64(1125899906842624),
		u32(0o755)]
	arguments := values.map(message_argument(it))
	format := '%s %d %u %jd %ju %o'
	assert C.snprintf(unsafe { &char(output.data) }, uint(output.len), unsafe { &char(format.str) },
		c'entry', i32(-7), u32(9), i64(-1099511627776), u64(1125899906842624), u32(0o755)) > 0
	assert render_localized_message(format, arguments)? == unsafe { tos_clone(output.data) }
	ordered := '%2$d [%1$s] %2$04d %%'
	assert C.snprintf(unsafe { &char(output.data) }, uint(output.len), unsafe { &char(ordered.str) },
		c'entry', i32(-7)) > 0
	assert render_localized_message(ordered, arguments)? == unsafe { tos_clone(output.data) }
	styled := '%3$#o:%2$+8jd:%1$-10.3s'
	styled_values := [MessageValue('abcdef'), i64(-123), u32(0o71)]
	assert C.snprintf(unsafe { &char(output.data) }, uint(output.len), unsafe { &char(styled.str) },
		c'abcdef', i64(-123), u32(0o71)) > 0
	assert render_localized_message(styled, styled_values.map(message_argument(it)))? == unsafe { tos_clone(output.data) }
	assert localized_message('path %s', 'entry\x00ignored') == 'path entry'
	assert localized_message('literal %%') == 'literal %'
}

fn test_localized_formats_reject_unsafe_or_mismatched_catalog_fields() {
	arguments := [MessageValue('entry')].map(message_argument(it))
	for format in ['%0$s', '%2$s', '%n', '%*s', 'trailing %', '%Ls', '%ls', '%d', '%1$s %s'] {
		assert render_localized_message(format, arguments) == none, format
	}
}

fn test_translated_extraction_errors_leave_action_records_in_english() ! {
	root := os.join_path(os.vtmp_dir(), 'alpm-localized-action-${os.getpid()}')
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or { eprintln(err) } }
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
	translated := C.setlocale(C.LC_ALL, c'en_US.UTF-8') != unsafe { nil }
	if !translated {
		assert C.setlocale(C.LC_ALL, c'C') != unsafe { nil }
	}
	assert os.setenv('LANGUAGE', 'zz', true) == 0
	localefixtures.write(os.join_path(root, 'catalog', 'zz', 'LC_MESSAGES', 'libalpm.mo'), {
		'could not extract %s (%s)\n': 'zz: %2$s @ %1$s\n'
	})!
	mut handle := initialize('/', root)!
	defer { handle.release() or { eprintln(err) } }
	logfile := os.join_path(root, 'action.log')
	handle.set_string_option(.logfile, logfile)!
	catalog := os.join_path(root, 'catalog')
	C.bindtextdomain(c'libalpm', unsafe { &char(catalog.str) })
	mut trace := LocaleActionTrace{}
	handle.set_log_callback(locale_action_error, &trace)!
	handle.record_extraction_failure('/package/file', error('reason'))
	assert trace.lines == [if translated {
		'zz: reason @ /package/file\n'
	} else {
		'could not extract /package/file (reason)\n'
	}]
	assert os.read_file(logfile)!.ends_with('] [ALPM] error: could not extract /package/file (reason)\n')
}
