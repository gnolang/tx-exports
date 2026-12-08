package leash

import (
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

var (
	idGen       seqid.ID
	mandates    avl.Tree // key(id) -> *Mandate
	byOwner     avl.Tree // string(owner) + "/" + key(id) -> uint64 id
	byAgent     avl.Tree // string(agent) + "/" + key(id) -> uint64 id
	totalLocked int64    // sum of Balance over all mandates
	counts      [4]int   // indexed by Status

	// selfAddr is this realm's address, captured once so non-crossing views
	// (Invariant, Render) can read the bank without a `cur` (env-notes §5.2).
	selfAddr address
	// selfLink is this realm's gnoweb path ("/r/<ns>/leash"), for Render links.
	selfLink string
)

func init(cur realm) {
	selfAddr = cur.Address()
	selfLink = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// key returns the sortable avl key for a mandate id.
func key(mid uint64) string { return seqid.ID(mid).String() }

// mustGet: avl.Tree.Get is single-return on v1.8.1-rc.1 (nil if absent; env-notes §2.5).
func mustGet(mid uint64) *Mandate {
	v := mandates.Get(key(mid))
	if v == nil {
		panic(ErrNotFound)
	}
	return v.(*Mandate)
}

// setStatus keeps O(1) status counters consistent. ALL status changes go through here.
func setStatus(m *Mandate, s Status) {
	counts[m.Status]--
	m.Status = s
	counts[s]++
}
