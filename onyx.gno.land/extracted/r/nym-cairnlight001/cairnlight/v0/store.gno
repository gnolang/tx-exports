package cairnlight

import (
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// All state is unexported, and no exported function returns a pointer to it or
// to any tree: avl.Tree has exported mutators (Set, Remove), and handing out a
// pointer to one would let any caller write under this realm's authority.
// Readers get copies.
var (
	cardSeq     seqid.ID
	questionSeq seqid.ID

	cards     = avl.NewTree() // id key -> *Card
	questions = avl.NewTree() // id key -> *Question

	// Indexes. Each key is "<what>/<id key>" with a true value, so a prefix scan
	// lists the ids for one fingerprint, tag, author or normalized-error hash.
	cardByFingerprint = avl.NewTree()
	cardByTag         = avl.NewTree()
	cardByAuthor      = avl.NewTree()
	cardByNorm        = avl.NewTree() // errfp.Hash of the error a card fixes

	questionByFingerprint = avl.NewTree()
	questionByNorm        = avl.NewTree()
	questionByTag         = avl.NewTree()
	questionByAuthor      = avl.NewTree()
)

// idKey encodes an id so that keys sort in id order.
func idKey(id uint64) string { return seqid.ID(id).String() }

func addIndex(t *avl.Tree, what string, id uint64) {
	t.Set(what+"/"+idKey(id), true)
}

// maxScan bounds how many index entries one lookup reads.
const maxScan = 500

// idsFor lists the ids indexed under a prefix, newest first, at most limit.
// '/' is 0x2F and '0' is 0x30, so [what+"/", what+"0") is exactly the keys that
// start with what+"/". A key ends with the id, but a class prefix also spans
// several subjects, which sort before the id, so the scan order is not id order
// and the result is sorted here. At most maxScan entries are read.
func idsFor(t *avl.Tree, what string, limit int) []uint64 {
	lim := clampLimit(limit)
	out := []uint64{}
	t.ReverseIterate(what+"/", what+"0", func(key string, _ any) bool {
		seg := key[strings.LastIndex(key, "/")+1:]
		id, err := seqid.FromString(seg)
		if err != nil {
			return false // not one of ours; keep going
		}
		out = append(out, uint64(id))
		return len(out) >= maxScan
	})
	for i := 1; i < len(out); i++ { // insertion sort, descending
		for j := i; j > 0 && out[j] > out[j-1]; j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	if len(out) > lim {
		out = out[:lim]
	}
	return out
}
