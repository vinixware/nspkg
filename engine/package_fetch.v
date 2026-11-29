// cache selection, output order and signature downloads follow pacman util.c/dload.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

import os

fn writable_cache_directory(path string) bool {
	info := os.stat(path) or { return false }
	return info.mode & 0o170000 == 0o040000 && info.mode & 0o222 != 0 && C.access(unsafe { &char(path.str) }, C.W_OK) == 0
}

pub fn (mut handle Handle) cache_directory() !string {
	handle.check()!
	for directory in handle.opts.lists[.cache_dirs] {
		info := os.stat(directory) or {
			handle.log(.warning, localized_message('no %s cache exists, creating...\n', directory))
			make_directory_mode(directory, 0o755) or {
				handle.diagnostics << 'could not create cache ${directory}: ${err.msg()}'
				continue
			}
			if writable_cache_directory(directory) {
				handle.log(.debug, 'using cachedir: ${directory}\n')
				return directory
			}
			continue
		}
		if info.mode & 0o170000 != 0o040000 {
			handle.log(.debug, 'skipping cachedir, not a directory: ${directory}\n')
		} else if C.faccessat(C.AT_FDCWD, unsafe { &char(directory.str) }, C.W_OK, C.AT_SYMLINK_NOFOLLOW) != 0 {
			reason := os.last_error().msg()
			handle.log(.debug, '"${directory}" is not writable: ${reason}\n')
			handle.log(.debug, 'skipping cachedir, not writable: ${directory}\n')
		} else if info.mode & 0o222 == 0 {
			handle.log(.debug, 'skipping cachedir, no write bits set: ${directory}\n')
		} else {
			handle.log(.debug, 'using cachedir: ${directory}\n')
			return directory
		}
	}
	// the source's inverted stat test ignores a valid TMPDIR; check it explicitly.
	temporary := os.getenv('TMPDIR')
	fallback := if temporary != '' && writable_cache_directory(temporary) {
		temporary
	} else {
		'/tmp'
	}
	if !writable_cache_directory(fallback) {
		return handle.fail(.retrieve_prepare, 'no writable package cache')
	}
	handle.add_string_list(.cache_dirs, fallback)!
	directory := handle.opts.lists[.cache_dirs].last()
	handle.diagnostics << 'could not find or create package cache, using ${directory}'
	handle.log(.debug, 'using cachedir: ${directory}\n')
	handle.log(.warning, localized_message("couldn't find or create package cache, using %s instead\n", directory))
	return directory
}

pub fn (mut handle Handle) fetch_package_urls(urls []string) ![]string {
	handle.begin_retrieval()!
	defer { handle.retrieval_active = false }
	directory := handle.cache_directory()!
	level := u32(handle.integer_option(.remote_file_siglevel)!)
	mut cached_paths := []string{}
	mut pending_names := []string{}
	mut requests := []DownloadRequest{}
	mut temporary_paths := []string{}
	mut by_name := map[string]string{}
	mut success := false
	defer {
		if !success {
			for path in temporary_paths {
				handle.remove_temporary_file(path)
				handle.remove_temporary_file(path + '.sig')
				handle.remove_temporary_file(path + '.sig.part')
			}
		}
	}
	for input in urls {
		url := c_string_prefix(input)
		if url == '' { return handle.fail(.wrong_args, 'empty package URL') }
		slash := url.last_index('/') or { -1 }
		basename := if slash >= 0 { url[slash + 1..] } else { '' }
		if basename != '' {
			cached := handle.find_cached_file(basename)!
			if cached.found {
				signature := if level & 1 != 0 {
					handle.find_cached_file(basename + '.sig')!
				} else {
					CachedFile{ found: true }
				}
				if signature.found {
					cached_paths << cached.path
					continue
				}
			}
		}
		usable := slash >= 0 && basename != '' && basename.contains('.pkg')
		mut name := basename
		if !usable {
			path := handle.temporary_download_name(directory)!
			temporary_paths << path
			name = path[directory.len..]
			if voidptr(handle.fetch_callback) != unsafe { nil } {
				handle.remove_temporary_file(path)
			}
		}
		if existing := by_name[name] {
			if existing != url {
				return handle.fail(.wrong_args, 'different URLs share a package filename')
			}
		} else {
			by_name[name] = url
			requests << DownloadRequest{
				url:                url
				filename:           name
				allow_resume:       usable
				unlink_on_fail:     !usable
				temporary:          !usable
				download_signature: level & 1 != 0
				signature_optional: level & 2 != 0
			}
		}
		pending_names << name
	}
	if requests.len > 0 {
		handle.retrieval_event(RetrievalEvent{ kind: .pkg_retrieve_start, packages: requests.len })
		handle.download_files(requests, directory) or {
			handle.log(.warning, localized_message('failed to retrieve some files\n'))
			handle.retrieval_event(RetrievalEvent{ kind: .pkg_retrieve_failed })
			return handle.fail(.retrieve, err.msg())
		}
		handle.retrieval_event(RetrievalEvent{ kind: .pkg_retrieve_done })
		for name in pending_names {
			file := handle.find_cached_file(name)!
			if !file.found {
				handle.log(.warning, localized_message('download completed successfully but no file in the cache\n'))
				return handle.fail(.retrieve, 'download completed but ${name} is not in the cache')
			}
			cached_paths << file.path
		}
	}
	success = true
	handle.check()!
	return cached_paths
}
