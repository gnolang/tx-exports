// Package packed is a sorted map of short strings that keeps many entries in
// one page. On chain, every object costs a few hundred bytes of storage
// deposit besides its content: an entry of a B+ tree of gno.land/p/nt/bptree
// is an object of its own and costs ~400 to ~2,500 bytes, where an entry of a
// page costs little more than its key and value.
//
// A page holds the keys and the values of its entries in one sorted list,
// read by binary search. The pages live in a B+ tree, each under its lowest bound: the first
// page under "", every other one under the key of its first entry when it
// was made. A page splits in two past maxPageEntries, and goes away once
// empty, except the first. Keys must not be empty.
package packed

import (
	"gno.land/p/nt/bptree/v0"
)

// maxPageEntries is the size past which a page splits in two. Larger pages
// cost less storage per entry, and more gas to write.
const maxPageEntries = 32

// Map is a sorted map from string keys to string values. The zero value is
// an empty map, ready to use.
//
// A page is one list of strings, the keys and the values in turn, sorted by
// key: one object to read and write, besides the entry of the B+ tree.
type Map struct {
	pages bptree.BPTree // the lowest bound of each page → the page, a []string
	size  int
}

// Size is the number of entries.
func (m *Map) Size() int { return m.size }

// Get returns the value of key.
func (m *Map) Get(key string) (string, bool) {
	if key == "" {
		return "", false
	}
	_, page, ok := m.pageOf(key)
	if !ok {
		return "", false
	}
	index, found := search(page, key)
	if !found {
		return "", false
	}
	return page[2*index+1], true
}

// Has reports whether key has a value.
func (m *Map) Has(key string) bool {
	_, ok := m.Get(key)
	return ok
}

// Set gives key the value; it returns true when key had one before.
func (m *Map) Set(key, value string) (updated bool) {
	if key == "" {
		panic("packed: empty key")
	}
	bound, page, ok := m.pageOf(key)
	if !ok {
		bound, page = "", nil
	}
	index, found := search(page, key)
	if found {
		if page[2*index+1] != value {
			page[2*index+1] = value
		}
		return true
	}
	// A new list of the exact size: a spare capacity would be stored too.
	next := make([]string, len(page)+2)
	copy(next, page[:2*index])
	next[2*index], next[2*index+1] = key, value
	copy(next[2*index+2:], page[2*index:])
	m.size++
	if len(next) <= 2*maxPageEntries {
		m.pages.Set(bound, next)
		return false
	}
	// The right half moves to a page of its own, under its first key.
	half := len(next) / 4 * 2
	left := make([]string, half)
	copy(left, next[:half])
	right := make([]string, len(next)-half)
	copy(right, next[half:])
	m.pages.Set(bound, left)
	m.pages.Set(right[0], right)
	return false
}

// Remove deletes key; it returns its value, and whether it had one.
func (m *Map) Remove(key string) (string, bool) {
	if key == "" {
		return "", false
	}
	bound, page, ok := m.pageOf(key)
	if !ok {
		return "", false
	}
	index, found := search(page, key)
	if !found {
		return "", false
	}
	value := page[2*index+1]
	m.size--
	if len(page) == 2 && bound != "" {
		m.pages.Remove(bound)
		return value, true
	}
	next := make([]string, len(page)-2)
	copy(next, page[:2*index])
	copy(next[2*index:], page[2*index+2:])
	m.pages.Set(bound, next)
	return value, true
}

// Iterate calls visit with each entry in key order, until visit returns
// true.
func (m *Map) Iterate(visit func(key, value string) bool) {
	m.IterateByOffset(0, m.size, visit)
}

// IterateByOffset calls visit with count entries at most in key order, from
// the one at position offset (0 for the first), until visit returns true.
func (m *Map) IterateByOffset(offset, count int, visit func(key, value string) bool) {
	if offset < 0 {
		offset = 0
	}
	m.pages.Iterate("", "", func(_ string, stored any) bool {
		if count <= 0 {
			return true
		}
		page := stored.([]string)
		entries := len(page) / 2
		if offset >= entries {
			offset -= entries
			return false
		}
		for i := offset; i < entries; i++ {
			count--
			if visit(page[2*i], page[2*i+1]) || count <= 0 {
				count = 0
				return true
			}
		}
		offset = 0
		return false
	})
}

// ReverseIterateByOffset calls visit with count entries at most in reverse
// key order, from the one at position offset from the end (0 for the last),
// until visit returns true.
func (m *Map) ReverseIterateByOffset(offset, count int, visit func(key, value string) bool) {
	if offset < 0 {
		offset = 0
	}
	m.pages.ReverseIterate("", "", func(_ string, stored any) bool {
		if count <= 0 {
			return true
		}
		page := stored.([]string)
		entries := len(page) / 2
		if offset >= entries {
			offset -= entries
			return false
		}
		for i := entries - 1 - offset; i >= 0; i-- {
			count--
			if visit(page[2*i], page[2*i+1]) || count <= 0 {
				count = 0
				return true
			}
		}
		offset = 0
		return false
	})
}

// IndexOf is the position of key in key order (0 for the first), and
// whether key has a value. It reads every page before the one of key.
func (m *Map) IndexOf(key string) (int, bool) {
	if key == "" {
		return 0, false
	}
	bound, page, ok := m.pageOf(key)
	if !ok {
		return 0, false
	}
	index, found := search(page, key)
	if !found {
		return 0, false
	}
	before := 0
	m.pages.Iterate("", bound, func(pageBound string, stored any) bool {
		if pageBound == bound {
			return true
		}
		before += len(stored.([]string)) / 2
		return false
	})
	return before + index, true
}

// pageOf finds the page that holds key, or would hold it.
func (m *Map) pageOf(key string) (bound string, page []string, ok bool) {
	m.pages.ReverseIterate("", key, func(pageBound string, stored any) bool {
		bound, page, ok = pageBound, stored.([]string), true
		return true
	})
	return
}

// search is the position of key among the entries of page, or where it
// goes, and whether it is there.
func search(page []string, key string) (int, bool) {
	lo, hi := 0, len(page)/2
	for lo < hi {
		mid := (lo + hi) / 2
		if page[2*mid] < key {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo, 2*lo < len(page) && page[2*lo] == key
}
