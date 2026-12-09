package lineage

// Pair is one key of a [Joined] view: the base half and the extension half,
// each with whether it is present.
type Pair struct {
	Base    string
	Ext     string
	HasBase bool
	HasExt  bool
}

// Joined reads a base map and an extension map keyed identically, as one.
//
// It is the EXTEND upgrade path. The first generation owns the base and keeps
// running; the successor owns only the extension, the fields the base never
// had, and writes base fields through the first generation's own API, so
// every consumer of the base stays current. Neither map shadows the other:
// a key's two halves are simply read side by side.
type Joined struct {
	base Reader
	ext  Reader
}

// Join pairs base with ext. Either may be any Reader.
func Join(base, ext Reader) Joined { return Joined{base: base, ext: ext} }

// Get is both halves of key.
func (j Joined) Get(key string) Pair {
	b, hb := j.base.Get(key)
	e, he := j.ext.Get(key)
	return Pair{Base: b, Ext: e, HasBase: hb, HasExt: he}
}

// Iterate walks the union of both maps' keys in [start, end), ascending. The
// extension is the cursor side of the merge, since it is usually the sparse
// one.
func (j Joined) Iterate(start, end string, cb func(key string, p Pair) bool) bool {
	return j.iterate(start, end, false, cb)
}

// ReverseIterate is Iterate, descending.
func (j Joined) ReverseIterate(start, end string, cb func(key string, p Pair) bool) bool {
	return j.iterate(start, end, true, cb)
}

func (j Joined) iterate(start, end string, reverse bool, cb func(key string, p Pair) bool) bool {
	return mergeIter(j.ext, j.base, start, end, reverse,
		func(k, ev string, eok bool, bv string, bok bool) bool {
			return cb(k, Pair{Base: bv, Ext: ev, HasBase: bok, HasExt: eok})
		})
}
