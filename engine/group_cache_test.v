module engine

fn test_group_cache_preserves_repeated_memberships_and_package_order() ! {
	mut db := &Database{ owner: &Handle{}, loaded: true }
	for index in 0 .. 1000 {
		db.packages << &Package{
			name:   'package-${index:04}'
			groups: if index % 2 == 0 { ['shared', 'other', 'shared'] } else { ['shared'] }
		}
	}
	groups := db.group_cache()!
	assert groups.map(it.name) == ['shared', 'other', 'shared']
	assert groups[0].packages == db.packages
	assert groups[1].packages.len == 500
	assert groups[2].packages == groups[1].packages
	for index, pkg in groups[2].packages {
		assert pkg == db.packages[index * 2]
	}
	assert db.get_group('shared')? == groups[0]
	assert db.group_cache()! == groups
}
