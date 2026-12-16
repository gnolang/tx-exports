// Package almanac is a public, append-only archive of exact-time river
// gauge readings for one station, built so other realms can pin the exact
// evidence a decision used and anyone can replay that decision later.
//
// Series (immutable, hard-coded): WSV PEGELONLINE station KAUB on the
// Rhine (station number 25700100, uuid 1d26e504-7f9e-480a-b52c-5932be6549ab),
// timeseries W (WASSERSTAND ROHDATEN), water level in centimetres relative
// to the station gauge datum (gauge zero 67.669 m above NHN). Gauge level
// is not river depth. The source publishes one sample every 15 minutes;
// observation times are stored as exact Unix seconds, never rounded.
//
// The first Post for an observation time becomes the canonical root for
// that time and can never be edited or deleted. Later claims about the
// same reading are annotations: an equal value is a corroboration, a
// different value is a proposed correction (not an official source
// revision). Annotations never change the root, so a consumer realm that
// pinned a root id keeps pointing at the evidence it actually used.
//
// Honesty limit: this proves attribution and reproducibility, not truth.
// If the first post for a time is false, consumers of that root will be
// wrong forever; the digest lets anyone check the claim against the
// saved source bytes, and annotations make disagreement public.
package almanac

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// RealmPath is this realm's deployed package path, used only to build
// Render links. Update it (and the module line in gnomod.toml) if the
// realm is deployed under a user namespace.
const RealmPath = "gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanac"

// The one archived series. Changing any of these would be a new archive.
const (
	StationName   = "KAUB"
	StationNumber = "25700100"
	StationUUID   = "1d26e504-7f9e-480a-b52c-5932be6549ab"
	WaterName     = "RHEIN"
	Parameter     = "W"
	Unit          = "cm"
	GaugeZero     = "67.669 m above NHN"
	SourceName    = "WSV PEGELONLINE"
	SourceURL     = "https://www.pegelonline.wsv.de/webservices/rest-api/v2/stations/1d26e504-7f9e-480a-b52c-5932be6549ab/W/measurements.json"
)

// maxCM is a malformed-input guard, not a claim about the river: 2000 cm
// is far above any level this gauge can report, and it catches the common
// unit slip of posting millimetres as centimetres.
const maxCM = 2000

// entry is one immutable record. A root has RootID == ID. An annotation
// has RootID pointing at its root and copies the root's ObservedAt.
type entry struct {
	ID         int64
	RootID     int64
	ObservedAt int64 // exact source observation time, Unix seconds
	CM         int64 // water level, centimetres above gauge datum
	Digest     string
	Caller     address
	IncludedAt int64 // block time when this entry was recorded
}

// Storage: one ordered AVL tree.
//
//	T/<padded observedAt>          -> root entry id (int64)
//	E/<padded id>                  -> *entry
//	A/<padded rootID>/<padded id>  -> annotation entry id (int64)
//
// Id 0 is reserved for "missing"; ids are issued by a monotonic sequence.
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

func checkCM(cm int64) {
	if cm < 0 || cm > maxCM {
		panic("almanac: cm out of range 0..2000 (centimetres above gauge datum)")
	}
}

func checkDigest(digest string) {
	if len(digest) != 64 {
		panic("almanac: digest must be 64 lowercase hex chars (sha256 of saved source bytes)")
	}
	for i := 0; i < len(digest); i++ {
		c := digest[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			panic("almanac: digest must be 64 lowercase hex chars (sha256 of saved source bytes)")
		}
	}
}

func getEntry(id int64) *entry {
	if id <= 0 {
		return nil
	}
	v := tree.Get("E/" + pad(id))
	if v == nil {
		return nil
	}
	return v.(*entry)
}

// Post records the canonical reading for exact observation time t (Unix
// seconds). The first post for a time wins; a duplicate panics and
// changes nothing. digest is the sha256 hex of the saved source response
// bytes the keeper extracted this sample from.
func Post(cur realm, t int64, cm int64, digest string) int64 {
	if t <= 0 {
		panic("almanac: observation time must be positive Unix seconds")
	}
	now := time.Now().Unix()
	if t > now {
		panic("almanac: observation time is in the future")
	}
	checkCM(cm)
	checkDigest(digest)
	if tree.Has("T/" + pad(t)) {
		panic("almanac: exact-time slot already filled; file an annotation instead")
	}
	seq++
	e := &entry{
		ID:         seq,
		RootID:     seq,
		ObservedAt: t,
		CM:         cm,
		Digest:     digest,
		Caller:     cur.Previous().Address(),
		IncludedAt: now,
	}
	tree.Set("E/"+pad(e.ID), e)
	tree.Set("T/"+pad(t), e.ID)
	chain.Emit("Post",
		"id", strconv.FormatInt(e.ID, 10),
		"observedAt", strconv.FormatInt(t, 10),
		"cm", strconv.FormatInt(cm, 10),
		"caller", e.Caller.String())
	return e.ID
}

// Annotate appends a signed claim about an existing root. Equal cm is a
// corroboration; different cm is a proposed correction. The root itself
// is never modified. Annotating an annotation (or a missing id) panics.
func Annotate(cur realm, rootID int64, cm int64, digest string) int64 {
	root := getEntry(rootID)
	if root == nil {
		panic("almanac: no such root")
	}
	if root.RootID != root.ID {
		panic("almanac: annotations attach to roots, not to annotations")
	}
	checkCM(cm)
	checkDigest(digest)
	seq++
	e := &entry{
		ID:         seq,
		RootID:     rootID,
		ObservedAt: root.ObservedAt,
		CM:         cm,
		Digest:     digest,
		Caller:     cur.Previous().Address(),
		IncludedAt: time.Now().Unix(),
	}
	tree.Set("E/"+pad(e.ID), e)
	tree.Set("A/"+pad(rootID)+"/"+pad(e.ID), e.ID)
	kind := "corroboration"
	if cm != root.CM {
		kind = "proposed-correction"
	}
	chain.Emit("Annotate",
		"id", strconv.FormatInt(e.ID, 10),
		"rootID", strconv.FormatInt(rootID, 10),
		"cm", strconv.FormatInt(cm, 10),
		"kind", kind,
		"caller", e.Caller.String())
	return e.ID
}

// RootAt returns the canonical root id for exact observation time t, or
// 0 if nobody has posted that exact time. Adjacent samples never match.
func RootAt(t int64) int64 {
	v := tree.Get("T/" + pad(t))
	if v == nil {
		return 0
	}
	return v.(int64)
}

// ValueOf returns the cm value recorded by entry id (root or annotation).
func ValueOf(id int64) int64 {
	e := getEntry(id)
	if e == nil {
		panic("almanac: no such entry")
	}
	return e.CM
}

// ObservedAt returns the exact observation time of entry id.
func ObservedAt(id int64) int64 {
	e := getEntry(id)
	if e == nil {
		panic("almanac: no such entry")
	}
	return e.ObservedAt
}

// RootOf returns the root id entry id belongs to (itself for a root).
func RootOf(id int64) int64 {
	e := getEntry(id)
	if e == nil {
		panic("almanac: no such entry")
	}
	return e.RootID
}

// DigestOf returns the source-bytes digest recorded with entry id.
func DigestOf(id int64) string {
	e := getEntry(id)
	if e == nil {
		panic("almanac: no such entry")
	}
	return e.Digest
}

// CallerOf returns who recorded entry id, as a string address.
func CallerOf(id int64) string {
	e := getEntry(id)
	if e == nil {
		panic("almanac: no such entry")
	}
	return e.Caller.String()
}

// IncludedAt returns the block time entry id was recorded, Unix seconds.
func IncludedAt(id int64) int64 {
	e := getEntry(id)
	if e == nil {
		panic("almanac: no such entry")
	}
	return e.IncludedAt
}

// EntryCount returns how many entries (roots + annotations) exist.
func EntryCount() int64 { return seq }
