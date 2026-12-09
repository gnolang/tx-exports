// Package keys is Totient's registry of Google's RS256 signing keys (spec
// rules 5, 19 and 20). The chain cannot fetch Google's key set itself, so
// attesters post each key, and a key becomes usable only when:
//
//   - Threshold attesters posted the same modulus for its kid (the deployer
//     alone at first; the plan is 2 of 3 independent attesters),
//   - a public delay (24 hours) has passed since the threshold was reached,
//     during which any attester can veto it,
//   - it has not been revoked by Threshold attesters, and
//   - it is less than 30 days past activation.
//
// Every change is recorded and shown on the realm's page.
package keys

import (
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-totient000/rs256"
)

const (
	Delay        int64 = 24 * 60 * 60      // seconds between threshold and activation
	Lifetime     int64 = 30 * 24 * 60 * 60 // seconds a key stays active
	MaxAttesters       = 9
	maxKidLen          = 128
	maxEvents          = 50
)

// Key is one Google signing key and its approval state.
type Key struct {
	Kid         string
	Modulus     []byte
	ProposedAt  int64
	Approvals   []address
	ActiveFrom  int64 // 0 until Threshold approvals
	Expires     int64
	VetoedBy    address
	VetoReason  string
	RevokeVotes []address
	Revoked     bool
}

var (
	// admin manages the attester set. It starts as the deployer and is meant
	// to move to GovDAO after the hackathon.
	admin     address  = "g1klqw9tsk75psgmtxptw04wrdux9nlck8x3esgr"
	attesters          = []address{"g1klqw9tsk75psgmtxptw04wrdux9nlck8x3esgr"}
	threshold          = 1
	keys      avl.Tree // kid -> *Key
	events    []string
)

// Lookup returns the modulus of an active key (rule 5), or an error naming
// why the key cannot be used. The returned slice is a copy.
func Lookup(kid string) ([]byte, error) {
	k := get(kid)
	if k == nil {
		return nil, ErrUnknownKey
	}
	now := time.Now().Unix()
	switch {
	case k.Revoked:
		return nil, ErrRevoked
	case k.VetoedBy != "":
		return nil, ErrVetoed
	case k.ActiveFrom == 0:
		return nil, ErrNotApproved
	case now < k.ActiveFrom:
		return nil, ErrInDelay
	case now >= k.Expires:
		return nil, ErrExpiredKey
	}
	out := make([]byte, len(k.Modulus))
	copy(out, k.Modulus)
	return out, nil
}

// Status reports "active" for a usable key, or why it cannot be used. It lets
// relayers and apps check a key without paying for a failing login.
func Status(kid string) string {
	if _, err := Lookup(kid); err != nil {
		return err.Error()
	}
	return "active"
}

// ProposeKey posts or approves Google's key kid with modulus nHex (hex, 256
// bytes). An attester fetches it from https://www.googleapis.com/oauth2/v3/certs.
// A second attester posting the same kid and modulus is an approval.
func ProposeKey(cur realm, kid, nHex string) {
	caller := cur.Previous().Address()
	mustAttester(caller)
	if kid == "" || len(kid) > maxKidLen {
		panic("keys: kid must be 1 to 128 bytes")
	}
	n, err := hex.DecodeString(nHex)
	if err != nil {
		panic("keys: modulus is not hex")
	}
	if err := rs256.CheckModulus(n); err != nil {
		panic(err.Error())
	}
	now := time.Now().Unix()
	k := get(kid)
	if k != nil && (k.Revoked || k.VetoedBy != "") {
		k = nil // a vetoed or revoked kid can be proposed afresh
	}
	if k == nil {
		k = &Key{Kid: kid, Modulus: n, ProposedAt: now}
		keys.Set(kid, k)
		emit("proposed " + kid + " by " + caller.String())
	} else if !bytesEqual(k.Modulus, n) {
		panic("keys: kid " + kid + " is pending with a different modulus; veto it first")
	}
	if has(k.Approvals, caller) {
		panic("keys: already approved by this attester")
	}
	k.Approvals = append(k.Approvals, caller)
	emit("approved " + kid + " by " + caller.String() + " (" + strconv.Itoa(len(k.Approvals)) + "/" + strconv.Itoa(threshold) + ")")
	if k.ActiveFrom == 0 && len(k.Approvals) >= threshold {
		k.ActiveFrom = now + Delay
		k.Expires = k.ActiveFrom + Lifetime
		emit("threshold reached for " + kid + ": active from " + fmtTime(k.ActiveFrom))
	}
}

// Veto blocks a key that is not active yet. Any single attester can veto.
func Veto(cur realm, kid, reason string) {
	caller := cur.Previous().Address()
	mustAttester(caller)
	k := get(kid)
	if k == nil || k.Revoked || k.VetoedBy != "" {
		panic("keys: nothing to veto for " + kid)
	}
	if k.ActiveFrom != 0 && time.Now().Unix() >= k.ActiveFrom {
		panic("keys: " + kid + " is already active; use Revoke")
	}
	if len(reason) > 280 {
		reason = reason[:280]
	}
	k.VetoedBy = caller
	k.VetoReason = reason
	emit("vetoed " + kid + " by " + caller.String() + ": " + reason)
}

// Revoke votes to disable a key at once. Threshold votes revoke it.
func Revoke(cur realm, kid string) {
	caller := cur.Previous().Address()
	mustAttester(caller)
	k := get(kid)
	if k == nil || k.Revoked {
		panic("keys: nothing to revoke for " + kid)
	}
	if has(k.RevokeVotes, caller) {
		panic("keys: already voted to revoke")
	}
	k.RevokeVotes = append(k.RevokeVotes, caller)
	emit("revoke vote on " + kid + " by " + caller.String())
	if len(k.RevokeVotes) >= threshold {
		k.Revoked = true
		emit("revoked " + kid)
	}
}

// SetAttesters replaces the attester set and threshold (rule 20). Admin only.
func SetAttesters(cur realm, list string, newThreshold int) {
	mustAdmin(cur.Previous().Address())
	var next []address
	for _, s := range strings.Split(list, ",") {
		a := address(strings.TrimSpace(s))
		if !a.IsValid() {
			panic("keys: invalid address " + s)
		}
		if has(next, a) {
			panic("keys: duplicate attester " + s)
		}
		next = append(next, a)
	}
	if len(next) == 0 || len(next) > MaxAttesters {
		panic("keys: need 1 to 9 attesters")
	}
	if newThreshold < 1 || newThreshold > len(next) {
		panic("keys: threshold must be between 1 and the number of attesters")
	}
	attesters = next
	threshold = newThreshold
	emit("attesters set to " + list + ", threshold " + strconv.Itoa(newThreshold))
}

// TransferAdmin hands the attester-set admin to another address (GovDAO).
func TransferAdmin(cur realm, to address) {
	mustAdmin(cur.Previous().Address())
	if !to.IsValid() {
		panic("keys: invalid address")
	}
	emit("admin moved from " + admin.String() + " to " + to.String())
	admin = to
}

// Threshold and Attesters expose the current trust settings.
func Threshold() int { return threshold }

func Attesters() []address {
	out := make([]address, len(attesters))
	copy(out, attesters)
	return out
}

func get(kid string) *Key {
	v := keys.Get(kid)
	if v == nil {
		return nil
	}
	return v.(*Key)
}

func mustAttester(a address) {
	if !has(attesters, a) {
		panic("keys: caller is not an attester")
	}
}

func mustAdmin(a address) {
	if a != admin {
		panic("keys: caller is not the admin")
	}
}

func has(list []address, a address) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}

func bytesEqual(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func emit(s string) {
	events = append(events, fmtTime(time.Now().Unix())+" "+s)
	if len(events) > maxEvents {
		events = events[len(events)-maxEvents:]
	}
}

func fmtTime(t int64) string {
	return time.Unix(t, 0).UTC().Format("2006-01-02 15:04 UTC")
}
