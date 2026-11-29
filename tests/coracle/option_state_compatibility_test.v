module coracle

import nspkg as facade
import nspkg.engine
import os

fn option_state_reference(handle &Handle, option engine.StringListOption, remove bool, value string) ! {
	match option {
		.cache_dirs {
			if remove {
				handle.option_remove_cachedir(value)!
			} else {
				handle.option_add_cachedir(value)!
			}
		}
		.hook_dirs {
			if remove {
				handle.option_remove_hookdir(value)!
			} else {
				handle.option_add_hookdir(value)!
			}
		}
		.no_upgrade {
			if remove {
				handle.option_remove_noupgrade(value)!
			} else {
				handle.option_add_noupgrade(value)!
			}
		}
		.no_extract {
			if remove {
				handle.option_remove_no_extract(value)!
			} else {
				handle.option_add_no_extract(value)!
			}
		}
		.ignore_packages {
			if remove {
				handle.option_remove_ignore_pkg(value)!
			} else {
				handle.option_add_ignore_pkg(value)!
			}
		}
		.ignore_groups {
			if remove {
				handle.option_remove_ignore_group(value)!
			} else {
				handle.option_add_ignore_group(value)!
			}
		}
		.overwrite_files {
			if remove {
				handle.option_remove_overwrite_file(value)!
			} else {
				handle.option_add_overwrite_file(value)!
			}
		}
		.architectures {
			if remove {
				handle.option_remove_architecture(value)!
			} else {
				handle.option_add_architecture(value)!
			}
		}
	}
}

fn option_state_public(handle &facade.Handle, option engine.StringListOption, remove bool, value string) ! {
	match option {
		.cache_dirs {
			if remove {
				handle.option_remove_cachedir(value)!
			} else {
				handle.option_add_cachedir(value)!
			}
		}
		.hook_dirs {
			if remove {
				handle.option_remove_hookdir(value)!
			} else {
				handle.option_add_hookdir(value)!
			}
		}
		.no_upgrade {
			if remove {
				handle.option_remove_noupgrade(value)!
			} else {
				handle.option_add_noupgrade(value)!
			}
		}
		.no_extract {
			if remove {
				handle.option_remove_no_extract(value)!
			} else {
				handle.option_add_no_extract(value)!
			}
		}
		.ignore_packages {
			if remove {
				handle.option_remove_ignore_pkg(value)!
			} else {
				handle.option_add_ignore_pkg(value)!
			}
		}
		.ignore_groups {
			if remove {
				handle.option_remove_ignore_group(value)!
			} else {
				handle.option_add_ignore_group(value)!
			}
		}
		.overwrite_files {
			if remove {
				handle.option_remove_overwrite_file(value)!
			} else {
				handle.option_add_overwrite_file(value)!
			}
		}
		.architectures {
			if remove {
				handle.option_remove_architecture(value)!
			} else {
				handle.option_add_architecture(value)!
			}
		}
	}
}

fn option_state_reference_values(handle &Handle, option engine.StringListOption) []string {
	match option {
		.cache_dirs { return handle.option_get_cachedirs().strs() }
		.hook_dirs {
			mut list := handle.option_get_hookdirs() or { return []string{} }
			return list.strs()
		}
		.no_upgrade { return handle.option_get_noupgrades().strs() }
		.no_extract { return handle.option_get_no_extracts().strs() }
		.ignore_packages { return handle.option_get_ignore_pkgs().strs() }
		.ignore_groups { return handle.option_get_ignore_groups().strs() }
		.overwrite_files { return handle.option_get_overwrite_files().strs() }
		.architectures {
			mut list := handle.option_get_architectures() or { return []string{} }
			return list.strs()
		}
	}
}

fn option_state_public_values(handle &facade.Handle, option engine.StringListOption) []string {
	match option {
		.cache_dirs { return handle.option_get_cachedirs().strs() }
		.hook_dirs {
			mut list := handle.option_get_hookdirs() or { return []string{} }
			return list.strs()
		}
		.no_upgrade { return handle.option_get_noupgrades().strs() }
		.no_extract { return handle.option_get_no_extracts().strs() }
		.ignore_packages { return handle.option_get_ignore_pkgs().strs() }
		.ignore_groups { return handle.option_get_ignore_groups().strs() }
		.overwrite_files { return handle.option_get_overwrite_files().strs() }
		.architectures {
			mut list := handle.option_get_architectures() or { return []string{} }
			return list.strs()
		}
	}
}

fn test_option_string_lists_preserve_c_boundaries_and_architecture_errors() ! {
	root := os.join_path(os.vtmp_dir(), 'alpm-option-state-${os.getpid()}')
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or { eprintln(err) } }
	old := initialize('/', root)!
	defer { old.release() or { eprintln(err) } }
	public := facade.initialize('/', root)!
	defer { public.release() or { eprintln(err) } }
	mut native := engine.initialize('/', root)!
	defer { native.release() or { eprintln(err) } }
	mut mismatches := []string{}
	for option in [engine.StringListOption.cache_dirs, .hook_dirs, .no_upgrade, .no_extract,
		.ignore_packages, .ignore_groups, .overwrite_files, .architectures] {
		// a repeated add and a missing remove must retain list order and duplicates.
		for remove in [false, true] {
			mut values := ['relative', 'relative\x00suffix', '/absolute/', '/absolute/\x00suffix',
				'missing']
			if option !in [.cache_dirs, .hook_dirs] { values << ['', '\x00suffix'] }
			for value in values {
				for prior in [false, true] {
					old.option_get_root()
					public.option_get_root()
					native.validate_handle()!
					if prior {
						if _ := old.register_syncdb('', 0) {
							assert false
						}
						if _ := public.register_syncdb('', 0) {
							assert false
						}
						if _ := native.register_syncdb('', 0) {
							assert false
						}
					}
					option_state_reference(old, option, remove, value)!
					option_state_public(public, option, remove, value)!
					if remove {
						native.remove_string_list(option, value)!
					} else {
						native.add_string_list(option, value)!
					}
					expected_error := int(old.errno())
					actual_errors := [int(public.errno()), int(native.errno())]
					if actual_errors != [expected_error, expected_error] {
						mismatches << '${option}/${remove}/${prior}/${value.bytes()}: errno ${actual_errors} != ${expected_error}'
					}
					expected := option_state_reference_values(old, option)
					actual := option_state_public_values(public, option)
					core_values := native.string_list(option)!
					if actual != expected || core_values != expected {
						mismatches << '${option}/${remove}/${prior}/${value.bytes()}: ${actual} / ${core_values} != ${expected}'
					}
				}
			}
		}
	}
	assert mismatches.len == 0, mismatches[..int_min(8, mismatches.len)].join('\n')
}

fn test_string_option_boundaries_and_missing_sandbox_user_match_c() ! {
	root := os.join_path(os.vtmp_dir(), 'alpm-string-option-state-${os.getpid()}')
	os.mkdir_all(root)!
	defer { os.rmdir_all(root) or { eprintln(err) } }
	old := initialize('/', root)!
	defer { old.release() or { eprintln(err) } }
	public := facade.initialize('/', root)!
	defer { public.release() or { eprintln(err) } }
	mut native := engine.initialize('/', root)!
	defer { native.release() or { eprintln(err) } }
	mut mismatches := []string{}
	for option in [engine.StringOption.logfile, .gpgdir, .db_extension, .sandbox_user] {
		mut values := [os.join_path(root, 'option'), os.join_path(root, 'option') + '\x00suffix']
		if option == .sandbox_user {
			values = ['root', 'root\x00suffix', 'alpm/no/such/user', 'root', '']
		} else if option != .gpgdir {
			values << ['', '\x00suffix']
		}
		for value in values {
			for prior in [false, true] {
				old.option_get_root()
				public.option_get_root()
				native.validate_handle()!
				if prior {
					if _ := old.register_syncdb('', 0) {
						assert false
					}
					if _ := public.register_syncdb('', 0) {
						assert false
					}
					if _ := native.register_syncdb('', 0) {
						assert false
					}
				}
				mut expected_code := -1
				mut expected_message := ''
				match option {
					.logfile {
						old.option_set_logfile(value) or {
							expected_code = err.code()
							expected_message = err.msg()
						}
					}
					.gpgdir {
						old.option_set_gpgdir(value) or {
							expected_code = err.code()
							expected_message = err.msg()
						}
					}
					.db_extension {
						old.option_set_dbext(value) or {
							expected_code = err.code()
							expected_message = err.msg()
						}
					}
					.sandbox_user {
						old.option_set_sandboxuser(value) or {
							expected_code = err.code()
							expected_message = err.msg()
						}
					}
				}
				mut actual_code := -1
				mut actual_message := ''
				match option {
					.logfile {
						public.option_set_logfile(value) or {
							actual_code = err.code()
							actual_message = err.msg()
						}
					}
					.gpgdir {
						public.option_set_gpgdir(value) or {
							actual_code = err.code()
							actual_message = err.msg()
						}
					}
					.db_extension {
						public.option_set_dbext(value) or {
							actual_code = err.code()
							actual_message = err.msg()
						}
					}
					.sandbox_user {
						public.option_set_sandboxuser(value) or {
							actual_code = err.code()
							actual_message = err.msg()
						}
					}
				}
				mut core_code := -1
				mut core_message := ''
				native.set_string_option(option, value) or {
					core_code = err.code()
					core_message = err.msg()
				}
				if [actual_code, core_code] != [expected_code, expected_code]
					|| [actual_message, core_message] != [expected_message, expected_message]
					|| [int(public.errno()), int(native.errno())] != [
						int(old.errno()),
						int(old.errno()),
					] {
					mismatches << '${option}/${prior}/${value.bytes()}: errors ${actual_code}/${core_code}/${int(public.errno())}/${int(native.errno())} != ${expected_code}/${int(old.errno())}'
				}
				expected := match option {
					.logfile { old.option_get_logfile() }
					.gpgdir { old.option_get_gpgdir() }
					.db_extension { old.option_get_dbext() }
					.sandbox_user {
						// the frozen getter dereferences NULL after a failed setter.
						ptr := C.oracle_alpm_option_get_sandboxuser(old)
						if ptr == unsafe { nil } { '' } else { unsafe { tos_clone(ptr) } }
					}
				}
				actual := match option {
					.logfile { public.option_get_logfile() }
					.gpgdir { public.option_get_gpgdir() }
					.db_extension { public.option_get_dbext() }
					.sandbox_user { public.option_get_sandboxuser() }
				}
				core_value := native.string_option(option)!
				if actual != expected || core_value != expected {
					mismatches << '${option}/${prior}/${value.bytes()}: values ${actual.bytes()}/${core_value.bytes()} != ${expected.bytes()}'
				}
			}
		}
	}
	assert mismatches.len == 0, mismatches[..int_min(8, mismatches.len)].join('\n')
}
