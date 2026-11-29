/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef NSPKG_NATIVE_LOCALE_H
#define NSPKG_NATIVE_LOCALE_H
#ifdef __linux__
/* glibc and musl both export these. GNU gettext's optional development
 * header redirects the calls to a separate libintl on Alpine. */
extern char *bindtextdomain(const char *, const char *);
extern char *dgettext(const char *, const char *);
#else
#include <libintl.h>
#endif
#endif
