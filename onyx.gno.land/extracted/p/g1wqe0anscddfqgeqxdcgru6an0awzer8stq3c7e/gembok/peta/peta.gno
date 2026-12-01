// Package peta ("map") is an ordered string-keyed map that only its owner
// realm can change, built on gembok.Lock. It is a separate package so that
// gembok.Counter users do not load avl (about 0.9M gas per transaction in v1.8).
package peta

import (
	"gno.land/p/g1wqe0anscddfqgeqxdcgru6an0awzer8stq3c7e/gembok"
	"gno.land/p/nt/avl/v0"
)

// Map is an ordered string-keyed map (avl.Tree inside) that only its owner
// realm can change. The tree is unexported and never returned, so its own
// mutators (avl.Tree.Set/Remove) are unreachable from outside.
//
// Map guards its structure, not the values: store values (strings, numbers,
// structs by value) or other gembok objects. A pointer to a mutable /p/
// object stored here is handed to anyone who calls Get.
type Map struct {
	lock gembok.Lock
	tree avl.Tree
}

// New returns an empty Map owned by the realm whose live cur is rlm.
func New(_ int, rlm realm) *Map {
	return &Map{lock: gembok.NewLock(0, rlm)}
}

// Set stores value under key and reports whether key already existed.
// rlm must be the owner realm's live cur.
func (m *Map) Set(_ int, rlm realm, key string, value any) (updated bool) {
	m.lock.Check(0, rlm, "peta.Map.Set")
	return m.tree.Set(key, value)
}

// Remove deletes key. rlm must be the owner realm's live cur.
func (m *Map) Remove(_ int, rlm realm, key string) (value any, removed bool) {
	m.lock.Check(0, rlm, "peta.Map.Remove")
	return m.tree.Remove(key)
}

// Get returns the value stored under key. Anyone may read.
func (m *Map) Get(key string) (value any, ok bool) {
	if !m.tree.Has(key) {
		return nil, false
	}
	return m.tree.Get(key), true
}

// Has reports whether key is present.
func (m *Map) Has(key string) bool { return m.tree.Has(key) }

// Size returns the number of keys.
func (m *Map) Size() int { return m.tree.Size() }

// Keys returns up to count keys in order, starting at offset.
// There is deliberately no callback iterator (see gno-security-guide.md §3 B).
func (m *Map) Keys(offset, count int) []string {
	var keys []string
	m.tree.IterateByOffset(offset, count, func(k string, _ any) bool {
		keys = append(keys, k)
		return false
	})
	return keys
}

// Owner returns the owner realm's package path.
func (m *Map) Owner() string { return m.lock.Owner() }
