// gettext lookup follows libalpm's util.h domain and alpm.c initialization.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

#include "@VMODROOT/engine/native_locale.h"

#flag darwin -lintl
#flag freebsd -lintl

fn C.bindtextdomain(const_domain &char, const_directory &char) &char
fn C.dgettext(const_domain &char, const_message &char) &char

fn initialize_locale() {
	C.bindtextdomain(c'libalpm', c'/usr/share/locale')
}

fn translated_message(message string) string {
	result := C.dgettext(c'libalpm', unsafe { &char(message.str) })
	if result == unsafe { nil } { return message }
	return unsafe { tos_clone(result) }
}
