module coracle

import nspkg as facade

fn test_filelist_lookup_matches_c_for_sorted_names_and_string_boundaries() {
	mut mismatches := []string{}
	for names in [
		[]string{},
		['one'],
		['', 'etc/', 'etc/a', 'etc/aa', 'etc/z', 'usr/', 'usr/bin/tool', 'é', '雪'],
	] {
		mut files := []File{}
		for index, name in names {
			files << File{ name: name.str, size: index + 1, mode: u32(0o100644) }
		}
		// the API's filelist and file records intentionally retain the C layout.
		list := Filelist{
			count: uint(files.len)
			files: if files.len == 0 { unsafe { nil } } else { files.data }
		}
		public := unsafe { &facade.Filelist(&list) }
		mut queries := ['', '\x00suffix', 'before', 'zzz', 'é', '雪', 'etc', 'etc/a', 'etc/ab',
			'usr/bin/tool', 'usr/bin/tool\x00ignored', 'missing\x00etc/a']
		for name in names {
			queries << [name, name + '\x00suffix', name + '/']
		}
		for query in queries {
			mut expected := -1
			if found := list.contains(query) {
				for index in 0 .. files.len {
					if voidptr(found) == voidptr(unsafe { &files[index] }) { expected = index }
				}
				assert expected >= 0
			}
			mut actual := -1
			if found := public.contains(query) {
				for index in 0 .. files.len {
					if voidptr(found) == voidptr(unsafe { &files[index] }) { actual = index }
				}
				assert actual >= 0
			}
			if actual != expected {
				mismatches << '${names}/${query.bytes()}: ${actual} != ${expected}'
			}
		}
	}
	assert unsafe { (&Filelist(nil)).contains('one') } == none
	assert unsafe { (&facade.Filelist(nil)).contains('one') } == none
	assert mismatches.len == 0, mismatches[..int_min(8, mismatches.len)].join('\n')
}
