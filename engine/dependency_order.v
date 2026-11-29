// iterative depth-first ordering follows pacman lib/libalpm/deps.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

pub struct DependencyCycle {
pub:
	package    &Package
	dependency &Package
}

pub struct DependencyOrder {
pub:
	packages []&Package
	cycles   []DependencyCycle
}

enum DependencyVertexState {
	unprocessed
	processing
	processed
}

struct DependencyVertex {
	pkg &Package
mut:
	end_child  int
	parent     int = -1
	next_child int
	state      DependencyVertexState
}

// Installed intermediaries are discovered after the target vertices. Keep
// their assigned positions so each row can recreate the original edge order.
fn link_loaded_dependencies(known_packages []&Package, local []&Package, mut vertices []DependencyVertex, mut edges []int) {
	index := dependency_index(known_packages, local, true)
	mut local_vertex := []int{len: local.len}
	mut matches := []int{}
	for row := 1; row < vertices.len; row++ {
		pkg := vertices[row].pkg
		if pkg.owner != unsafe { nil } {
			mut owner := pkg.owner
			owner.check() or { continue }
		}
		vertices[row].next_child = edges.len
		matches.clear()
		for dep in pkg.depends {
			for link := index.head(dep.name()); link != 0; {
				entry := index.links[link - 1]
				link = entry.next
				slot := entry.position
				if !index.package_at(slot).satisfies(dep) { continue }
				if slot < known_packages.len {
					matches << slot
				} else {
					offset := slot - known_packages.len
					known := local_vertex[offset]
					matches << if known > 0 {
						known
					} else {
						known_packages.len + local.len + offset
					}
				}
			}
		}
		matches.sort()
		mut previous := -1
		for match_position in matches {
			if previous == match_position { continue }
			previous = match_position
			if match_position < known_packages.len + local.len {
				edges << match_position
			} else {
				offset := match_position - known_packages.len - local.len
				local_vertex[offset] = vertices.len
				edges << vertices.len
				vertices << DependencyVertex{ pkg: local[offset] }
			}
		}
		vertices[row].end_child = edges.len
	}
}

fn dependency_vertices(targets []&Package, installed []&Package, ignore []&Package, mut edges []int) []DependencyVertex {
	if targets.len == 0 { return [] }
	mut local := []&Package{}
	if installed.len > 0 {
		excluded := dependency_index(targets, ignore, false)
		local = installed.filter(!excluded.has_name(it.name))
	}
	mut vertices := []DependencyVertex{cap: targets.len}
	for pkg in targets { vertices << DependencyVertex{ pkg: pkg } }
	for index := 0; index < vertices.len; index++ {
		// The first scan reads lazy metadata in the original order. Once those
		// reads succeeded, the remaining rows can use an index without changing
		// callbacks or diagnostics. A single leaf never needs an index.
		if index == 1 && vertices.all(it.pkg.desc_loaded) && local.all(it.desc_loaded) {
			known := if vertices.len == targets.len { targets } else { vertices.map(it.pkg) }
			link_loaded_dependencies(known, local, mut vertices, mut edges)
			break
		}
		pkg := vertices[index].pkg
		vertices[index].next_child = edges.len
		for child := 0; child < vertices.len; child++ {
			if depends_on(pkg, vertices[child].pkg) {
				edges << child
			}
		}
		// installed intermediaries can express ordering between targets without
		// becoming transaction targets themselves. each is added only once.
		mut kept := 0
		for i, candidate in local {
			if depends_on(pkg, candidate) {
				edges << vertices.len
				vertices << DependencyVertex{ pkg: candidate }
			} else {
				if kept != i { local[kept] = candidate }
				kept++
			}
		}
		local.trim(kept)
		vertices[index].end_child = edges.len
	}
	return vertices
}

pub fn order_dependencies(targets []&Package, installed []&Package, ignore []&Package, reverse bool) DependencyOrder {
	mut edges := []int{cap: targets.len}
	mut vertices := dependency_vertices(targets, installed, ignore, mut edges)
	mut result := []&Package{cap: targets.len}
	mut cycles := []DependencyCycle{}
	for top in 0 .. vertices.len {
		if vertices[top].state != .unprocessed { continue }
		mut current := top
		for current >= 0 {
			vertices[current].state = .processing
			mut descend := false
			for vertices[current].next_child < vertices[current].end_child {
				child := edges[vertices[current].next_child]
				vertices[current].next_child++
				if vertices[child].state == .unprocessed {
					vertices[child].parent = current
					current = child
					descend = true
					break
				}
				// Targets occupy the initial vertices; installed intermediaries are
				// appended later, so membership needs no scan of the target list.
				if vertices[child].state == .processing && child < targets.len {
					mut ancestor := current
					for ancestor >= targets.len {
						ancestor = vertices[ancestor].parent
					}
					if ancestor >= 0 && ancestor != child {
						cycles << DependencyCycle{ package: vertices[ancestor].pkg, dependency: vertices[child].pkg }
					}
				}
			}
			if !descend {
				if current < targets.len {
					result << vertices[current].pkg
				}
				vertices[current].state = .processed
				current = vertices[current].parent
			}
		}
	}
	if reverse { result.reverse_in_place() }
	return DependencyOrder{ packages: result, cycles: cycles }
}
