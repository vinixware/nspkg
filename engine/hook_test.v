module engine

import os

struct HookLogTrace {
mut:
	levels []LogLevel
	lines  []string
}

fn record_hook_log(context voidptr, level LogLevel, message string) {
	mut trace := unsafe { &HookLogTrace(context) }
	if level !in [.error, .warning] { return }
	trace.levels << level
	trace.lines << message
}

fn test_hook_rejects_unsafe_inputs_with_streamed_diagnostics() ! {
	base := os.join_path(os.vtmp_dir(), 'hook-unsafe-input-${os.getpid()}')
	for name in ['db', 'hooks'] { os.mkdir_all(os.join_path(base, name))! }
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut handle := initialize('/', os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	mut trace := &HookLogTrace{}
	handle.set_log_callback(record_hook_log, trace)!
	for text in ['[Trigger]\nType\n', '[Trigger]\nTarget\n', '[Action]\nDescription\n',
		'[Action]\nDepends\n', '[Action]\nExec=/bin/sh\x00ignored\n'] {
		trace.lines.clear()
		trace.levels.clear()
		if _ := handle.parse_hook('/fixture/unsafe.hook', 'unsafe.hook', text) {
			assert false
		}
		assert trace.lines.len == 1
		assert trace.levels == [LogLevel.error]
		assert trace.lines[0].contains('/fixture/unsafe.hook')
		assert trace.lines[0].contains('invalid value (null)') || trace.lines[0].contains('NUL byte')
	}
	// a device-backed hook must fail before a read; /dev/zero never reaches EOF.
	hooks := os.join_path(base, 'hooks')
	path := os.join_path(hooks, 'unsafe.hook')
	os.symlink('/dev/zero', path)!
	handle.set_string_list(.hook_dirs, [hooks])!
	trace.lines.clear()
	trace.levels.clear()
	loaded, failed := handle.load_hooks()
	assert failed
	assert loaded.len == 0
	assert trace.lines == ['hook is not a regular file: ${path}\n']
	assert trace.levels == [LogLevel.error]
	assert !handle.process_active
}

fn test_hook_command_quoting_and_validation() ! {
	assert hook_wordsplit('/bin/tool a" b" \'c d\' ""')! == ['/bin/tool', 'a b', 'c d', '']
	assert hook_wordsplit(r'/bin/tool a\ b \"quote\"')! == ['/bin/tool', 'a\\', 'b', '"quote"']
	for command in ["/bin/tool 'unfinished", '/bin/tool "unfinished'] {
		if _ := hook_wordsplit(command) {
			assert false
		}
	}
	base := os.join_path(os.vtmp_dir(), 'hook-parser-${os.getpid()}')
	os.mkdir_all(base)!
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut handle := initialize('/', base)!
	defer { handle.release() or { eprintln(err) } }
	assert handle.parse_hook('mask.hook', 'mask.hook', '# masked\n')!.triggers.len == 0
	valid := '[Trigger]\nOperation=Remove\nType=Package\nTarget=*\n[Action]\nWhen=PreTransaction\nExec=/bin/tool\n'
	assert handle.parse_hook('valid.hook', 'valid.hook', valid)!.command == ['/bin/tool']
	assert handle.parse_hook('empty.hook', 'empty.hook', valid.replace('Exec=/bin/tool', 'Exec='))!.command.len == 0
	for text in [valid.replace('Type=Package', 'Type=File'), valid.replace('Operation=Remove\n', ''),
		valid.replace('Target=*\n', ''), valid.replace('Exec=/bin/tool\n', ''),
		valid.replace('When=PreTransaction', 'When=Whenever'), '[Unknown]\n', 'When=PreTransaction\n'] {
		if _ := handle.parse_hook('invalid.hook', 'invalid.hook', text) {
			assert false, text
		}
	}
}

fn trigger_fixture() &Transaction {
	old := &Package{
		name:  'upgrade'
		files: [PackageFile{ name: 'shared' }, PackageFile{ name: 'old' }]
	}
	return &Transaction{
		flags:  transaction_flag_0
		add:    [
			&Package{
				name:  'install'
				files: [PackageFile{ name: 'new' }, PackageFile{ name: 'shared' }]
			},
			&Package{ name: 'upgrade', files: [PackageFile{ name: 'shared' }], old_package: old },
		]
		remove: [
			&Package{
				name:  'remove'
				files: [PackageFile{ name: 'removed' }, PackageFile{ name: 'shared' }]
			},
			old,
		]
	}
}

fn test_hook_trigger_classifies_shared_paths_package_upgrades_and_noextract() ! {
	trans := trigger_fixture()
	for kind in [HookTriggerType.package, .path] {
		for operation in [u8(1), 2, 4, 7] {
			mut hook := TransactionHook{ needs_targets: true, triggers: [HookTrigger{ kind: kind, operations: operation, targets: ['*'] }] }
			assert hook.triggered(trans, [])
			expected := if kind == .package {
				match operation {
					1 { ['install'] }
					2 { ['upgrade'] }
					4 { ['remove'] }
					else { ['install', 'remove', 'upgrade'] }
				}
			} else {
				match operation {
					1 { ['new'] }
					2 { ['shared'] }
					4 { ['old', 'removed'] }
					else { ['new', 'old', 'removed', 'shared'] }
				}
			}
			assert hook.matches == expected
		}
	}
	for operations in u8(1) .. 8 {
		for target in ['new', 'shared', 'removed', 'old', 'absent', '*'] {
			trigger := HookTrigger{ kind: .path, operations: operations, targets: [target] }
			mut with_targets := TransactionHook{ needs_targets: true, triggers: [trigger] }
			mut without_targets := TransactionHook{ triggers: [trigger] }
			assert without_targets.triggered(trans, ['new']) == with_targets.triggered(trans, ['new'])
		}
	}
	mut hook := TransactionHook{
		needs_targets: true
		triggers:      [
			HookTrigger{ kind: .path, operations: 7, targets: ['*', '!removed'] },
			HookTrigger{ kind: .path, operations: 7, targets: ['shared'] },
		]
	}
	assert hook.triggered(trans, ['new', 'shared'])
	assert hook.matches == ['old', 'shared']
	mut upgrade := TransactionHook{ triggers: [HookTrigger{ kind: .path, operations: 2, targets: ['shared'] }] }
	assert !upgrade.triggered(trans, ['shared'])
}

fn test_hook_override_masks_and_order_exclude_suffix() ! {
	base := os.join_path(os.vtmp_dir(), 'native-hook-load-${os.getpid()}')
	for part in ['root', 'db', 'low', 'high'] { os.mkdir_all(os.join_path(base, part))! }
	defer { os.rmdir_all(base) or { eprintln(err) } }
	mut handle := initialize(os.join_path(base, 'root'), os.join_path(base, 'db'))!
	defer { handle.release() or { eprintln(err) } }
	low := os.join_path(base, 'low')
	high := os.join_path(base, 'high')
	handle.set_string_list(.hook_dirs, [low, high])!
	for name in ['a.hook', 'a-.hook', 'masked.hook'] { os.write_file(os.join_path(low, name), '')! }
	os.symlink('/dev/null', os.join_path(high, 'masked.hook'))!
	os.write_file(os.join_path(low, 'ignored'), 'invalid')!
	hooks, failed := handle.load_hooks()
	assert !failed
	assert hooks.map(it.name) == ['a.hook', 'a-.hook', 'masked.hook']
	assert hooks[2].triggers.len == 0
	assert handle.opts.lists[.hook_dirs] == [low + '/', high + '/']
}
