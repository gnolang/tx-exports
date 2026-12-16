// Package watchtower is a generic threshold-watch consumer over the
// Almanac multi-series database. Anyone can open a watch on any
// registered series at a future exact observation time; anyone can
// resolve it once Almanac holds the canonical first print for that
// (series, time). The receipt pins record ID, value and result exactly
// once — later corrections in Almanac never rewrite it. This is the
// pattern any market/realm uses to settle against Almanac data.
package watchtower2

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	almanac "gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanacdb2"
)

const maxHorizon = 30 * 24 * 60 * 60

type watch struct {
	ID        int64
	Series    string
	Obs       int64
	Threshold int64
	AtLeast   bool
	Opener    address
	OpenedAt  int64

	Resolved   bool
	RecordID   int64
	Anchor     int64
	Value      int64
	Met        bool
	ResolvedAt int64
	Resolver   address
}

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

// Open commits a watch: will series at exact obs be >= threshold
// (atLeast) or <= threshold? Series must already be registered in
// Almanac. Backdating panics — commitment precedes evidence.
func Open(cur realm, series string, obs, threshold int64, atLeast bool) int64 {
	now := time.Now().Unix()
	if obs <= now {
		panic("watchtower: obs must be in the future; no backdating")
	}
	if obs > now+maxHorizon {
		panic("watchtower: obs too far ahead (max 30 days)")
	}
	if _, _, _, _, _, ok := almanac.GetSeriesRules(series); !ok {
		panic("watchtower: unknown series in Almanac")
	}
	seq++
	w := &watch{ID: seq, Series: series, Obs: obs, Threshold: threshold,
		AtLeast: atLeast, Opener: cur.Previous().Address(), OpenedAt: now}
	tree.Set("W/"+pad(w.ID), w)
	chain.Emit("Open", "id", strconv.FormatInt(w.ID, 10), "series", series,
		"obs", strconv.FormatInt(obs, 10),
		"threshold", strconv.FormatInt(threshold, 10),
		"atLeast", strconv.FormatBool(atLeast))
	return w.ID
}

// Resolve settles against Almanac's canonical first print for the
// exact (series, obs). No exact-time reading yet: panic, stays
// pending, adjacent samples never substituted. Re-resolve is a no-op
// returning the stored result.
func Resolve(cur realm, id int64) bool {
	w := getWatch(id)
	if w == nil {
		panic("watchtower: no such watch")
	}
	if w.Resolved {
		return w.Met
	}
	value, anchor, recordID, ok := almanac.GetCanonical(w.Series, w.Obs)
	if !ok {
		panic("watchtower: no exact-time reading in Almanac yet; watch stays pending")
	}
	w.Value, w.Anchor, w.RecordID = value, anchor, recordID
	if w.AtLeast {
		w.Met = value >= w.Threshold
	} else {
		w.Met = value <= w.Threshold
	}
	w.Resolved = true
	w.ResolvedAt = time.Now().Unix()
	w.Resolver = cur.Previous().Address()
	chain.Emit("Resolve", "id", strconv.FormatInt(w.ID, 10),
		"series", w.Series, "recordID", strconv.FormatInt(recordID, 10),
		"value", strconv.FormatInt(value, 10),
		"met", strconv.FormatBool(w.Met))
	return w.Met
}

func WatchCount() int64 { return seq }

func IsResolved(id int64) bool {
	w := getWatch(id)
	if w == nil {
		panic("watchtower: no such watch")
	}
	return w.Resolved
}

// ReceiptOf returns series, obs, threshold, atLeast, pinned recordID,
// value, met. Panics while pending.
func ReceiptOf(id int64) (string, int64, int64, bool, int64, int64, bool) {
	w := getWatch(id)
	if w == nil {
		panic("watchtower: no such watch")
	}
	if !w.Resolved {
		panic("watchtower: watch still pending")
	}
	return w.Series, w.Obs, w.Threshold, w.AtLeast, w.RecordID, w.Value, w.Met
}

// WatchOf returns the public fields of any watch, pending or resolved.
func WatchOf(id int64) (string, int64, int64, bool, bool) {
	w := getWatch(id)
	if w == nil {
		panic("watchtower: no such watch")
	}
	return w.Series, w.Obs, w.Threshold, w.AtLeast, w.Resolved
}
