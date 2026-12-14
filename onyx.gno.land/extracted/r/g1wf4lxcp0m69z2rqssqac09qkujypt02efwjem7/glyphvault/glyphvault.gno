// Package glyphvault is an on-chain ledger of Glyph Vault tablets.
//
// Glyph Vault (https://glyph.mmix.biz) turns a file and a password into a PNG
// made of coloured triangles: a clay tablet for the browser age. This realm
// lets anyone seal the SHA-256 fingerprint of such a tablet on Gno.land, so
// that later anyone can check that this exact image existed at a given block
// and who sealed it first.
//
// Only fingerprints go on chain. The file, the password and the image itself
// never leave the user's machine.
package glyphvault

import (
	"chain/runtime"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	// HashLen is the length of a hex-encoded SHA-256 digest.
	HashLen = 64
	// MaxNoteLen caps the optional note in bytes.
	MaxNoteLen = 140
)

// Seal is one sealed fingerprint. Fields are unexported so that callers can
// only read seals through the functions below.
type Seal struct {
	id     seqid.ID
	hash   string
	note   string
	sealer address
	height int64
	at     time.Time
}

var (
	nextID  seqid.ID
	byHash  = avl.NewTree() // hash -> *Seal
	byOrder = avl.NewTree() // id.Binary() -> *Seal, in sealing order
	bySeal  = avl.NewTree() // sealer + "/" + id.Binary() -> *Seal
)

// SealHash records the SHA-256 fingerprint of a glyph tablet (64 hex chars,
// any case) with an optional note of up to 140 bytes. The first seal of a
// fingerprint wins: sealing it again panics, so the earliest block stays the
// proof. It returns the sequence number of the new seal.
func SealHash(cur realm, hash, note string) int {
	h := normalizeHash(hash)
	if h == "" {
		panic("hash must be 64 hex characters (SHA-256)")
	}
	if len(note) > MaxNoteLen {
		panic("note is longer than 140 bytes")
	}
	if byHash.Has(h) {
		panic("this fingerprint is already sealed; look it up with Verify")
	}

	s := &Seal{
		id:     nextID.Next(),
		hash:   h,
		note:   strings.TrimSpace(note),
		sealer: cur.Previous().Address(),
		height: runtime.ChainHeight(),
		at:     time.Now(),
	}
	byHash.Set(h, s)
	byOrder.Set(s.id.Binary(), s)
	bySeal.Set(s.sealer.String()+"/"+s.id.Binary(), s)
	return int(s.id)
}

// Verify reports whether a fingerprint has been sealed, and if so by whom,
// at which block height and at what block time (Unix seconds).
func Verify(hash string) (sealed bool, sealer address, height int64, unix int64, note string) {
	s := lookup(hash)
	if s == nil {
		return false, "", 0, 0, ""
	}
	return true, s.sealer, s.height, s.at.Unix(), s.note
}

// Count returns the number of sealed fingerprints.
func Count() int {
	return byHash.Size()
}

func lookup(hash string) *Seal {
	h := normalizeHash(hash)
	if h == "" {
		return nil
	}
	v := byHash.Get(h)
	if v == nil {
		return nil
	}
	return v.(*Seal)
}

// normalizeHash lower-cases a hex SHA-256 digest and returns "" when the
// input is not exactly 64 hex characters.
func normalizeHash(hash string) string {
	h := strings.ToLower(strings.TrimSpace(hash))
	if len(h) != HashLen {
		return ""
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return ""
		}
	}
	return h
}
