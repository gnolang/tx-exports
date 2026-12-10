package lineage

import (
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/cow/v0"
	"gno.land/p/nt/bptree/v0"
)

// Stored values carry a one-byte marker, so a tombstone can never collide
// with a value: "=" then the value, or "-" alone. A byte per entry is cheaper
// than any struct (a declared struct value costs ~347 B of storage here).
const (
	valuePrefix = "="
	tombstone   = "-"
)

// bptreeFanout is the B+ tree's node width. 32 is what the storage numbers in
// the Options doc were measured with.
const bptreeFanout = 32

// store is the tree under one layer, with the marker left on every value and
// [start, end) ranges in both directions.
type store interface {
	Get(key string) (string, bool)
	Has(key string) bool
	Set(key, raw string)
	Remove(key string) bool
	Size() int
	Iterate(start, end string, cb func(key, raw string) bool) bool
	ReverseIterate(start, end string, cb func(key, raw string) bool) bool
}

// flatStore is a B+ tree: about 490 B of storage per row, no clone.
type flatStore struct{ t *bptree.BPTree }

func newFlat() flatStore { return flatStore{bptree.NewBPTreeN(bptreeFanout)} }

func (s flatStore) Get(key string) (string, bool) {
	v := s.t.Get(key)
	if v == nil {
		return "", false
	}
	return v.(string), true
}
func (s flatStore) Has(key string) bool { return s.t.Has(key) }
func (s flatStore) Set(key, raw string) { s.t.Set(key, raw) }
func (s flatStore) Remove(key string) bool {
	_, removed := s.t.Remove(key)
	return removed
}
func (s flatStore) Size() int { return s.t.Size() }
func (s flatStore) Iterate(start, end string, cb func(key, raw string) bool) bool {
	return s.t.Iterate(start, end, func(k string, v any) bool { return cb(k, v.(string)) })
}

// ReverseIterate skips end: the B+ tree, like cow, treats it as inclusive.
func (s flatStore) ReverseIterate(start, end string, cb func(key, raw string) bool) bool {
	return s.t.ReverseIterate(start, end, func(k string, v any) bool {
		if end != "" && k == end {
			return false
		}
		return cb(k, v.(string))
	})
}

// cowStore is a copy-on-write AVL tree: about 2,160 B of storage per row, and
// an O(1) clone, which is what a snapshot is.
type cowStore struct{ t *cow.Tree }

func newCow() cowStore { return cowStore{cow.NewTree()} }

func (s cowStore) Get(key string) (string, bool) {
	v, ok := s.t.Get(key)
	if !ok {
		return "", false
	}
	return v.(string), true
}
func (s cowStore) Has(key string) bool { return s.t.Has(key) }
func (s cowStore) Set(key, raw string) { s.t.Set(key, raw) }
func (s cowStore) Remove(key string) bool {
	_, removed := s.t.Remove(key)
	return removed
}
func (s cowStore) Size() int       { return s.t.Size() }
func (s cowStore) clone() cowStore { return cowStore{s.t.Clone()} }
func (s cowStore) Iterate(start, end string, cb func(key, raw string) bool) bool {
	return s.t.Iterate(start, end, func(k string, v any) bool { return cb(k, v.(string)) })
}

// ReverseIterate skips end: cow's reverse traversal treats it as inclusive.
func (s cowStore) ReverseIterate(start, end string, cb func(key, raw string) bool) bool {
	return s.t.ReverseIterate(start, end, func(k string, v any) bool {
		if end != "" && k == end {
			return false
		}
		return cb(k, v.(string))
	})
}

// layer is one level of a lineage: a local tree that may mask a parent. It is
// a value type holding pointers, so handing one to another realm hands out a
// read path and nothing else: every field is unexported and no method writes.
//
// A Map reads through a layer over its own tree; View returns the same layer,
// so it stays live; Pin and SnapshotReader return a layer over a clone, so
// they stay put.
type layer struct {
	tree   store
	parent Reader
	depth  int
}

// Get is the value for key: this layer first, then the parent chain. A
// tombstone here masks whatever the parent holds.
func (l layer) Get(key string) (string, bool) {
	if raw, ok := l.tree.Get(key); ok {
		if raw == tombstone {
			return "", false
		}
		return raw[len(valuePrefix):], true
	}
	if l.parent != nil {
		return l.parent.Get(key)
	}
	return "", false
}

// Has reports whether Get would find key.
func (l layer) Has(key string) bool {
	_, ok := l.Get(key)
	return ok
}

// Iterate walks every visible key in [start, end) ascending, merging this
// layer over the parent chain: local wins, tombstones hide. An empty bound
// is open. The callback returns true to stop, and Iterate reports whether it
// did.
func (l layer) Iterate(start, end string, cb func(key, value string) bool) bool {
	return l.iterate(start, end, false, cb)
}

// ReverseIterate is Iterate, descending. The range is still [start, end).
func (l layer) ReverseIterate(start, end string, cb func(key, value string) bool) bool {
	return l.iterate(start, end, true, cb)
}

// Depth is how many layers this one reads through, itself included.
func (l layer) Depth() int { return l.depth }

func (l layer) iterate(start, end string, reverse bool, cb func(key, value string) bool) bool {
	local := l.tree
	if l.parent == nil {
		f := func(k, raw string) bool {
			if raw == tombstone {
				return false
			}
			return cb(k, raw[len(valuePrefix):])
		}
		if reverse {
			return local.ReverseIterate(start, end, f)
		}
		return local.Iterate(start, end, f)
	}
	return mergeIter(local, l.parent, start, end, reverse,
		func(k, lv string, lok bool, pv string, pok bool) bool {
			if lok {
				if lv == tombstone {
					return false
				}
				return cb(k, lv[len(valuePrefix):])
			}
			return cb(k, pv)
		})
}

// source is the iteration half of a Reader, which is all a merge needs.
type source interface {
	Iterate(start, end string, cb func(key, value string) bool) bool
	ReverseIterate(start, end string, cb func(key, value string) bool) bool
}

// seek is the first key of s in [start, end), in the walk's direction.
func seek(s source, start, end string, reverse bool) (string, string, bool) {
	var k, v string
	found := false
	cb := func(key, value string) bool {
		k, v, found = key, value, true
		return true
	}
	if reverse {
		s.ReverseIterate(start, end, cb)
	} else {
		s.Iterate(start, end, cb)
	}
	return k, v, found
}

// mergeIter walks the union of a's and b's keys in [start, end), in order,
// handing emit both sides of each key. b is iterated natively and a through a
// cursor that costs one seek per key, so a should be the smaller side (a
// local layer against the chain above it). emit returns true to stop.
func mergeIter(a, b source, start, end string, reverse bool,
	emit func(key, av string, aok bool, bv string, bok bool) bool) bool {
	ak, av, aok := seek(a, start, end, reverse)
	advance := func() {
		if reverse {
			ak, av, aok = seek(a, start, ak, true)
		} else {
			ak, av, aok = seek(a, ak+"\x00", end, false)
		}
	}
	walk := func(bk, bv string) bool {
		for aok && before(ak, bk, reverse) {
			if emit(ak, av, true, "", false) {
				return true
			}
			advance()
		}
		if aok && ak == bk {
			stop := emit(ak, av, true, bv, true)
			advance()
			return stop
		}
		return emit(bk, "", false, bv, true)
	}
	var stopped bool
	if reverse {
		stopped = b.ReverseIterate(start, end, walk)
	} else {
		stopped = b.Iterate(start, end, walk)
	}
	if stopped {
		return true
	}
	for aok {
		if emit(ak, av, true, "", false) {
			return true
		}
		advance()
	}
	return false
}

func before(x, y string, reverse bool) bool {
	if reverse {
		return x > y
	}
	return x < y
}
