// POSIX regex flags and matching order follow pacman lib/libalpm/db.c.
module engine

#include <regex.h>

@[typedef]
struct C.regex_t {}

fn C.regcomp(&C.regex_t, &char, int) int
fn C.regexec(&C.regex_t, &char, uint, voidptr, int) int
fn C.regfree(&C.regex_t)
fn C.regerror(int, &C.regex_t, &char, uint) uint

fn regex_matches(expression &C.regex_t, text string) bool {
	return C.regexec(expression, unsafe { &char(text.str) }, 0, unsafe { nil }, 0) == 0
}

fn filter_search_packages(mut packages []&Package, needle string) ! {
	mut expression := &C.regex_t{}
	status := C.regcomp(expression, unsafe { &char(needle.str) }, C.REG_EXTENDED | C.REG_NOSUB | C.REG_ICASE | C.REG_NEWLINE)
	if status != 0 {
		length := C.regerror(status, expression, unsafe { nil }, 0)
		mut buffer := []u8{len: int(length)}
		C.regerror(status, expression, unsafe { &char(buffer.data) }, length)
		return error(if buffer.len > 0 {
			unsafe { tos_clone(buffer.data) }
		} else {
			'invalid regex'
		})
	}
	defer { C.regfree(expression) }
	mut count := 0
	for pointer in packages {
		// lazy getters change package metadata, not array membership.
		mut pkg := unsafe { pointer }
		pkg.load_description() or { pkg.diagnostics << err.msg() }
		mut matched := regex_matches(expression, pkg.name) || pkg.name.contains(needle)
		if !matched { matched = regex_matches(expression, pkg.desc) }
		if !matched {
			for provision in pkg.provides {
				if regex_matches(expression, provision.name()) {
					matched = true
					break
				}
			}
		}
		if !matched {
			for group in pkg.groups {
				if regex_matches(expression, group) {
					matched = true
					break
				}
			}
		}
		if matched {
			packages[count] = pkg
			count++
		}
	}
	packages.trim(count)
}

pub fn (mut db Database) search(needles []string) ![]&Package {
	db.check()!
	if db.usage & 2 == 0 { return []&Package{} }
	db.ensure_package_cache()!
	if needles.len == 0 { return []&Package{} }
	// Lazy metadata callbacks may modify the database during a search.
	mut result := db.packages.clone()
	for needle in needles {
		filter_search_packages(mut result, c_string_prefix(needle)) or {
			return db.owner.fail(.invalid_regex, err.msg())
		}
	}
	// Release references to discarded packages stored past the trimmed length.
	if result.len == 0 { return []&Package{} }
	if result.len < result.cap { return result[..result.len].clone() }
	return result
}
