// Package riverwatch is a demonstration threshold watch over the Almanac
// Kaub archive (gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanac). Anyone can open a watch on a future
// exact observation time; anyone can later resolve it. Resolution reads
// only almanac.RootAt(t) — the canonical root for that exact time — and
// persists the receipt (root id, observed time, value, threshold, result)
// exactly once. Later annotations on that root cannot change the receipt,
// so the decision can be replayed and audited forever.
//
// This is a demonstration, not an official navigation or safety advisory.
package riverwatch

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	almanac "gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanac"
)

// RealmPath is this realm's deployed package path, used only to build
// Render links. Update it (and gnomod.toml) if deployed under a namespace.
const RealmPath = "gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/riverwatch"

// maxHorizon bounds how far ahead a watch may be opened (30 days), a
// malformed-input guard against typo'd timestamps.
const maxHorizon = 30 * 24 * 60 * 60

type watch struct {
	ID          int64
	T           int64 // exact observation time watched, Unix seconds
	ThresholdCM int64
	Opener      address
	OpenedAt    int64

	Resolved   bool
	RootID     int64 // pinned almanac root the decision used
	ObservedAt int64
	CM         int64
	Met        bool // CM >= ThresholdCM
	ResolvedAt int64
	Resolver   address
}

// Storage: W/<padded id> -> *watch. Id 0 is reserved for "missing".
var (
	tree = avl.NewTree()
	seq  int64
)

func pad(n int64) string {
	s := strconv.FormatInt(n, 10)
	if len(s) < 19 {
		s = strings.Repeat("0", 19-len(s)) + s
	}
	return s
}

func getWatch(id int64) *watch {
	if id <= 0 {
		return nil
	}
	v := tree.Get("W/" + pad(id))
	if v == nil {
		return nil
	}
	return v.(*watch)
}

// Open commits a watch on future exact observation time t: will the Kaub
// gauge level at t be at least thresholdCM centimetres? Opening in the
// past (backdating) panics — the commitment must precede the evidence.
func Open(cur realm, t int64, thresholdCM int64) int64 {
	now := time.Now().Unix()
	if t <= now {
		panic("riverwatch: watch time must be in the future; no backdating")
	}
	if t > now+maxHorizon {
		panic("riverwatch: watch time too far ahead (max 30 days)")
	}
	if thresholdCM < 0 || thresholdCM > 2000 {
		panic("riverwatch: threshold out of range 0..2000 cm")
	}
	seq++
	w := &watch{
		ID:          seq,
		T:           t,
		ThresholdCM: thresholdCM,
		Opener:      cur.Previous().Address(),
		OpenedAt:    now,
	}
	tree.Set("W/"+pad(w.ID), w)
	chain.Emit("Open",
		"id", strconv.FormatInt(w.ID, 10),
		"t", strconv.FormatInt(t, 10),
		"thresholdCM", strconv.FormatInt(thresholdCM, 10),
		"opener", w.Opener.String())
	return w.ID
}

// Resolve settles watch id against the canonical Almanac root for its
// exact time. Permissionless. If no reading for that exact time exists
// yet, it panics and the watch stays pending — adjacent samples are
// never substituted. Resolving an already-resolved watch returns the
// stored result and changes nothing.
func Resolve(cur realm, id int64) bool {
	w := getWatch(id)
	if w == nil {
		panic("riverwatch: no such watch")
	}
	if w.Resolved {
		return w.Met
	}
	rootID := almanac.RootAt(w.T)
	if rootID == 0 {
		panic("riverwatch: no exact-time reading in Almanac yet; watch stays pending")
	}
	w.RootID = rootID
	w.ObservedAt = almanac.ObservedAt(rootID)
	w.CM = almanac.ValueOf(rootID)
	w.Met = w.CM >= w.ThresholdCM
	w.Resolved = true
	w.ResolvedAt = time.Now().Unix()
	w.Resolver = cur.Previous().Address()
	chain.Emit("Resolve",
		"id", strconv.FormatInt(w.ID, 10),
		"rootID", strconv.FormatInt(w.RootID, 10),
		"cm", strconv.FormatInt(w.CM, 10),
		"thresholdCM", strconv.FormatInt(w.ThresholdCM, 10),
		"met", strconv.FormatBool(w.Met),
		"resolver", w.Resolver.String())
	return w.Met
}

// WatchCount returns how many watches have been opened.
func WatchCount() int64 { return seq }

// IsResolved reports whether watch id has a persisted receipt.
func IsResolved(id int64) bool {
	w := getWatch(id)
	if w == nil {
		panic("riverwatch: no such watch")
	}
	return w.Resolved
}

// TimeOf returns the exact observation time watch id watches.
func TimeOf(id int64) int64 {
	w := getWatch(id)
	if w == nil {
		panic("riverwatch: no such watch")
	}
	return w.T
}

// ThresholdOf returns watch id's threshold in cm.
func ThresholdOf(id int64) int64 {
	w := getWatch(id)
	if w == nil {
		panic("riverwatch: no such watch")
	}
	return w.ThresholdCM
}

// PinnedRoot returns the Almanac root id watch id resolved against, or
// 0 while pending.
func PinnedRoot(id int64) int64 {
	w := getWatch(id)
	if w == nil {
		panic("riverwatch: no such watch")
	}
	return w.RootID
}

// ReceiptOf returns the persisted decision evidence for a resolved watch:
// pinned root, its observed time and value, the threshold, and the result.
// Anyone can recompute met == (cm >= thresholdCM) and check the root in
// Almanac. Panics while the watch is pending.
func ReceiptOf(id int64) (int64, int64, int64, int64, bool) {
	w := getWatch(id)
	if w == nil {
		panic("riverwatch: no such watch")
	}
	if !w.Resolved {
		panic("riverwatch: watch still pending")
	}
	return w.RootID, w.ObservedAt, w.CM, w.ThresholdCM, w.Met
}
