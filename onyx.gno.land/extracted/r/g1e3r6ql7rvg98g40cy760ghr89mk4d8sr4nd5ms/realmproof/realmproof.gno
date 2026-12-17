// Package realmproof is an on-chain registry of signed attestations about
// other realms and packages. Anyone can review a realm off-chain, then publish
// a verdict (safe / warning / unsafe) plus the sha256 of their review output.
// Each attestation requires a small ugnot deposit as a spam guard.
package realmproof

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	VerdictSafe    uint8 = 1
	VerdictWarning uint8 = 2
	VerdictUnsafe  uint8 = 3

	// MinDeposit is the minimum ugnot that must be sent with Attest (1 GNOT).
	// The deposit stays in the realm; it is not refunded on Revoke.
	MinDeposit int64 = 1_000_000

	MaxNoteLen = 280
)

// Error messages (exported so tests and callers can match them).
const (
	ErrBadTarget      = "target must start with gno.land/r/ or gno.land/p/"
	ErrBadVerdict     = "verdict must be 1 (safe), 2 (warning) or 3 (unsafe)"
	ErrBadEvidence    = "evidenceHash must be 64 lowercase hex characters"
	ErrNoteTooLong    = "note must be at most 280 characters"
	ErrLowDeposit     = "deposit below minimum of 1000000ugnot"
	ErrNotDirect      = "attest must be called directly by a user"
	ErrAlreadyActive  = "attester already has an active attestation for this target; revoke it first"
	ErrNotFound       = "attestation not found"
	ErrNotOwner       = "only the attester can revoke this attestation"
	ErrAlreadyRevoked = "attestation already revoked"
)

type Attestation struct {
	ID           uint64
	Target       string  // realm/package path, e.g. "gno.land/r/demo/foo"
	Attester     address // who signed the attestation
	Verdict      uint8   // 1=safe, 2=warning, 3=unsafe
	EvidenceHash string  // sha256 (hex) of the off-chain review output
	Note         string
	Deposit      int64 // ugnot
	CreatedAt    int64 // unix seconds (block time)
	Revoked      bool
}

var (
	nextID uint64

	// attestations: idKey(id) -> *Attestation
	attestations avl.Tree
	// byTarget: target -> []uint64 (attestation IDs, insertion order)
	byTarget avl.Tree
	// active: target + "|" + attester -> uint64 (ID of the active attestation)
	active avl.Tree
)

// Attest publishes a new attestation about target and returns its ID.
// The call must send at least MinDeposit ugnot.
func Attest(cur realm, target string, verdict uint8, evidenceHash string, note string) uint64 {
	// The deposit is read from OriginSend, which is only meaningful when the
	// user called this realm directly (not through an intermediate realm).
	if !cur.Previous().IsUserCall() {
		panic(ErrNotDirect)
	}
	validateTarget(target)
	validateVerdict(verdict)
	validateEvidence(evidenceHash)
	if len(note) > MaxNoteLen {
		panic(ErrNoteTooLong)
	}
	deposit := unsafe.OriginSend().AmountOf("ugnot")
	if deposit < MinDeposit {
		panic(ErrLowDeposit)
	}

	attester := cur.Previous().Address()
	ak := activeKey(target, attester)
	if active.Has(ak) {
		panic(ErrAlreadyActive)
	}

	nextID++
	a := &Attestation{
		ID:           nextID,
		Target:       target,
		Attester:     attester,
		Verdict:      verdict,
		EvidenceHash: evidenceHash,
		Note:         note,
		Deposit:      deposit,
		CreatedAt:    time.Now().Unix(),
	}
	attestations.Set(idKey(a.ID), a)

	var ids []uint64
	if v := byTarget.Get(target); v != nil {
		ids = v.([]uint64)
	}
	byTarget.Set(target, append(ids, a.ID))
	active.Set(ak, a.ID)
	return a.ID
}

// Revoke marks the caller's attestation id as revoked. Only the original
// attester can revoke. Revoked attestations stay visible but no longer count
// toward Score, and the attester may then Attest the same target again.
// The deposit is not refunded.
func Revoke(cur realm, id uint64) {
	a := mustGet(id)
	if a.Attester != cur.Previous().Address() {
		panic(ErrNotOwner)
	}
	if a.Revoked {
		panic(ErrAlreadyRevoked)
	}
	a.Revoked = true
	active.Remove(activeKey(a.Target, a.Attester))
}

// GetAttestations returns copies of all attestations (including revoked ones)
// for target, oldest first. Returns an empty slice if there are none.
func GetAttestations(target string) []Attestation {
	v := byTarget.Get(target)
	if v == nil {
		return []Attestation{}
	}
	ids := v.([]uint64)
	out := make([]Attestation, 0, len(ids))
	for _, id := range ids {
		out = append(out, *mustGet(id))
	}
	return out
}

// Score counts non-revoked attestations for target: verdict 1 (safe) is
// positive, verdict 3 (unsafe) is negative, verdict 2 (warning) counts as
// neither.
func Score(target string) (positive int, negative int) {
	v := byTarget.Get(target)
	if v == nil {
		return 0, 0
	}
	for _, id := range v.([]uint64) {
		a := mustGet(id)
		if a.Revoked {
			continue
		}
		switch a.Verdict {
		case VerdictSafe:
			positive++
		case VerdictUnsafe:
			negative++
		}
	}
	return positive, negative
}

// --- helpers ---

func mustGet(id uint64) *Attestation {
	v := attestations.Get(idKey(id))
	if v == nil {
		panic(ErrNotFound)
	}
	return v.(*Attestation)
}

func validateTarget(target string) {
	if !strings.HasPrefix(target, "gno.land/r/") && !strings.HasPrefix(target, "gno.land/p/") {
		panic(ErrBadTarget)
	}
	// Require something after the prefix and allow only characters that
	// appear in package paths, so targets are safe in links and index keys.
	if len(target) <= len("gno.land/r/") || len(target) > 256 {
		panic(ErrBadTarget)
	}
	for i := 0; i < len(target); i++ {
		c := target[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == '/' || c == '_' || c == '-' || c == '.'
		if !ok {
			panic(ErrBadTarget)
		}
	}
}

func validateVerdict(v uint8) {
	if v != VerdictSafe && v != VerdictWarning && v != VerdictUnsafe {
		panic(ErrBadVerdict)
	}
}

func validateEvidence(h string) {
	if len(h) != 64 {
		panic(ErrBadEvidence)
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			panic(ErrBadEvidence)
		}
	}
}

// idKey zero-pads IDs so avl iteration order matches numeric order.
func idKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	return strings.Repeat("0", 20-len(s)) + s
}

func activeKey(target string, attester address) string {
	return target + "|" + attester.String()
}
