// Package keys (v2) is Totient's registry of Google's RS256 signing keys (spec
// rules 5, 19 and 20). The chain cannot fetch Google's key set itself, so
// attesters post each key. A key is usable only when:
//
//   - Threshold of the CURRENT attesters posted the same modulus for its kid
//     (approvals from removed attesters no longer count),
//   - a public delay (24 hours) has passed since then, during which any
//     attester can veto it once,
//   - the (kid, modulus) pair was never revoked: revocation is permanent,
//   - it is less than 30 days past activation (threshold attesters can renew
//     a key that already served without a new delay), and
//   - no attester has paused the registry.
//
// Governance changes (the attester set, the admin) wait GovDelay in public,
// and a new admin must accept. Every change is emitted as a chain event and
// shown on the realm's page.
package keys

import (
	"chain"
	"crypto/sha256"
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
	GovDelay     int64 = 48 * 60 * 60      // seconds a governance change waits
	MaxAttesters       = 9
	maxKidLen          = 128
	maxReason          = 280
	maxLog             = 50
)

// Key is one Google signing key that reached threshold.
type Key struct {
	Kid         string
	Modulus     []byte
	Approvals   []address // who approved this activation
	ActiveFrom  int64
	Expires     int64
	Renewals    int
	Vetoed      bool
	VetoedBy    address
	VetoReason  string
	RevokeVotes []address
	Revoked     bool
}

// proposal collects approvals for one (kid, modulus) pair before threshold.
// Several moduli may be pending for one kid, so an attester posting a wrong
// modulus first cannot block the right one.
type proposal struct {
	Kid        string
	Modulus    []byte
	ProposedAt int64
	Approvals  []address
}

type govChange struct {
	Attesters []address
	Threshold int
	Admin     address
	ETA       int64
}

var (
	keys      avl.Tree // kid -> *Key
	proposals avl.Tree // pairID -> *proposal
	revoked   avl.Tree // pairID -> true, forever
	vetoers   avl.Tree // pairID -> []address that already vetoed this pair

	paused       bool
	pausedBy     address
	pauseReason  string
	unpauseVotes []address

	pendingSet   *govChange // attester set waiting for GovDelay
	pendingAdmin *govChange // admin waiting for GovDelay and acceptance
	cancelVotes  []address  // attesters voting to cancel scheduled changes

	logs   avl.Tree // zero-padded seq -> string
	logSeq int
)

// Lookup returns the modulus of an active key (rule 5), or an error naming
// why the key cannot be used. The returned slice is a copy.
func Lookup(kid string) ([]byte, error) {
	if paused {
		return nil, ErrPaused
	}
	k := get(kid)
	if k == nil {
		if hasProposal(kid) {
			return nil, ErrNotApproved
		}
		return nil, ErrUnknownKey
	}
	now := time.Now().Unix()
	switch {
	case k.Revoked:
		return nil, ErrRevoked
	case k.Vetoed:
		return nil, ErrVetoed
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
// bytes) from https://www.googleapis.com/oauth2/v3/certs. When threshold
// current attesters posted the same pair, the key enters its public delay, or,
// if the same pair already served, its 30 days are renewed at once.
func ProposeKey(cur realm, kid, nHex string) {
	caller := cur.Previous().Address()
	mustAttester(caller)
	mustKid(kid)
	n, err := hex.DecodeString(nHex)
	if err != nil {
		panic("keys: modulus is not hex")
	}
	if err := rs256.CheckModulus(n); err != nil {
		panic(err.Error())
	}
	id := pairID(kid, n)
	if revoked.Has(id) {
		panic("keys: this kid and modulus were revoked for good")
	}
	now := time.Now().Unix()
	if k := get(kid); k != nil && !k.Revoked && !k.Vetoed && now < k.ActiveFrom && bytesEqual(k.Modulus, n) {
		panic("keys: " + kid + " is already in its public delay")
	}
	var p *proposal
	if v := proposals.Get(id); v != nil {
		p = v.(*proposal)
	} else {
		p = &proposal{Kid: kid, Modulus: n, ProposedAt: now}
		proposals.Set(id, p)
		event("KeyProposed", "kid", kid, "modulus", fingerprint(n), "by", caller.String())
	}
	if has(p.Approvals, caller) {
		panic("keys: already approved by this attester")
	}
	p.Approvals = append(p.Approvals, caller)
	count := countCurrent(p.Approvals)
	event("KeyApproved", "kid", kid, "modulus", fingerprint(n), "by", caller.String(),
		"approvals", strconv.Itoa(count), "threshold", strconv.Itoa(threshold))
	if count >= threshold {
		promote(id, p, now)
	}
}

func promote(id string, p *proposal, now int64) {
	k := get(p.Kid)
	if k != nil && !k.Revoked && !k.Vetoed && bytesEqual(k.Modulus, p.Modulus) {
		if now < k.ActiveFrom {
			panic("keys: " + p.Kid + " is already in its public delay")
		}
		// The same pair already passed its delay and served: renew it.
		k.Expires = now + Lifetime
		k.Renewals++
		k.RevokeVotes = nil
		proposals.Remove(id)
		event("KeyRenewed", "kid", p.Kid, "expires", strconv.FormatInt(k.Expires, 10))
		return
	}
	if k != nil && !k.Revoked && !k.Vetoed && now < k.Expires {
		panic("keys: " + p.Kid + " is registered with a different modulus; revoke it first")
	}
	k = &Key{
		Kid:        p.Kid,
		Modulus:    p.Modulus,
		Approvals:  p.Approvals,
		ActiveFrom: now + Delay,
		Expires:    now + Delay + Lifetime,
	}
	keys.Set(p.Kid, k)
	proposals.Remove(id)
	event("KeyThreshold", "kid", p.Kid, "modulus", fingerprint(p.Modulus),
		"activeFrom", strconv.FormatInt(k.ActiveFrom, 10))
}

// Veto blocks a key during its public delay. Any single attester can veto a
// given (kid, modulus) once; threshold attesters can then propose it again,
// which starts a fresh delay that the same attester cannot veto again.
func Veto(cur realm, kid, reason string) {
	caller := cur.Previous().Address()
	mustAttester(caller)
	k := get(kid)
	if k == nil || k.Revoked || k.Vetoed {
		panic("keys: nothing to veto for this kid")
	}
	if time.Now().Unix() >= k.ActiveFrom {
		panic("keys: key is already active; use Revoke")
	}
	id := pairID(kid, k.Modulus)
	var prior []address
	if v := vetoers.Get(id); v != nil {
		prior = v.([]address)
	}
	if has(prior, caller) {
		panic("keys: this attester already vetoed this key once")
	}
	vetoers.Set(id, append(prior, caller))
	k.Vetoed = true
	k.VetoedBy = caller
	k.VetoReason = cleanReason(reason)
	event("KeyVetoed", "kid", kid, "by", caller.String(), "reason", k.VetoReason)
}

// Revoke votes to disable a key for good. Threshold current attesters revoke
// it, and the same kid and modulus can never be approved again.
func Revoke(cur realm, kid string) {
	caller := cur.Previous().Address()
	mustAttester(caller)
	k := get(kid)
	if k == nil || k.Revoked {
		panic("keys: nothing to revoke for this kid")
	}
	if has(k.RevokeVotes, caller) {
		panic("keys: already voted to revoke")
	}
	k.RevokeVotes = append(k.RevokeVotes, caller)
	count := countCurrent(k.RevokeVotes)
	event("KeyRevokeVote", "kid", kid, "by", caller.String(), "votes", strconv.Itoa(count))
	if count >= threshold {
		k.Revoked = true
		revoked.Set(pairID(kid, k.Modulus), true)
		event("KeyRevoked", "kid", kid, "modulus", fingerprint(k.Modulus))
	}
}

// Pause is the emergency brake: any one attester or the admin stops every
// lookup at once, so no new logins succeed. Unpausing needs threshold.
func Pause(cur realm, reason string) {
	caller := cur.Previous().Address()
	if !has(attesters, caller) && caller != admin {
		panic("keys: only an attester or the admin can pause")
	}
	if paused {
		panic("keys: already paused")
	}
	paused = true
	pausedBy = caller
	pauseReason = cleanReason(reason)
	unpauseVotes = nil
	event("Paused", "by", caller.String(), "reason", pauseReason)
}

// Unpause votes to lift the pause. Threshold current attesters lift it.
func Unpause(cur realm) {
	caller := cur.Previous().Address()
	mustAttester(caller)
	if !paused {
		panic("keys: not paused")
	}
	if has(unpauseVotes, caller) {
		panic("keys: already voted to unpause")
	}
	unpauseVotes = append(unpauseVotes, caller)
	count := countCurrent(unpauseVotes)
	event("UnpauseVote", "by", caller.String(), "votes", strconv.Itoa(count))
	if count >= threshold {
		paused = false
		pausedBy = ""
		pauseReason = ""
		unpauseVotes = nil
		event("Unpaused")
	}
}

// ProposeAttesters schedules a new attester set and threshold (rule 20). It
// takes effect only after GovDelay, through ApplyAttesters. Admin only.
func ProposeAttesters(cur realm, list string, newThreshold int) {
	mustAdmin(cur.Previous().Address())
	var next []address
	for _, s := range strings.Split(list, ",") {
		a := address(strings.TrimSpace(s))
		if !a.IsValid() {
			panic("keys: invalid attester address")
		}
		if has(next, a) {
			panic("keys: duplicate attester")
		}
		next = append(next, a)
	}
	if len(next) == 0 || len(next) > MaxAttesters {
		panic("keys: need 1 to 9 attesters")
	}
	if newThreshold < 1 || newThreshold > len(next) {
		panic("keys: threshold must be between 1 and the number of attesters")
	}
	eta := time.Now().Unix() + GovDelay
	pendingSet = &govChange{Attesters: next, Threshold: newThreshold, ETA: eta}
	cancelVotes = nil
	event("AttestersProposed", "attesters", joinAddrs(next), "threshold", strconv.Itoa(newThreshold),
		"eta", strconv.FormatInt(eta, 10))
}

// ApplyAttesters puts a scheduled attester set in force once GovDelay passed.
// Anyone can call it. Votes and approvals are always counted against the set
// in force, so removed attesters lose their weight at once.
func ApplyAttesters(cur realm) {
	if pendingSet == nil {
		panic("keys: no attester change scheduled")
	}
	if time.Now().Unix() < pendingSet.ETA {
		panic("keys: attester change is still in its public delay")
	}
	attesters = pendingSet.Attesters
	threshold = pendingSet.Threshold
	pendingSet = nil
	unpauseVotes = nil
	cancelVotes = nil
	event("AttestersChanged", "attesters", joinAddrs(attesters), "threshold", strconv.Itoa(threshold))
}

// TransferAdmin schedules a hand-over of the admin role. The new admin must
// call AcceptAdmin after GovDelay. Admin only.
func TransferAdmin(cur realm, to address) {
	mustAdmin(cur.Previous().Address())
	if !to.IsValid() {
		panic("keys: invalid address")
	}
	eta := time.Now().Unix() + GovDelay
	pendingAdmin = &govChange{Admin: to, ETA: eta}
	cancelVotes = nil
	event("AdminProposed", "from", admin.String(), "to", to.String(), "eta", strconv.FormatInt(eta, 10))
}

// AcceptAdmin completes a scheduled hand-over. Only the new admin can call it.
func AcceptAdmin(cur realm) {
	caller := cur.Previous().Address()
	if pendingAdmin == nil || caller != pendingAdmin.Admin {
		panic("keys: no admin hand-over for this caller")
	}
	if time.Now().Unix() < pendingAdmin.ETA {
		panic("keys: admin hand-over is still in its public delay")
	}
	event("AdminChanged", "from", admin.String(), "to", caller.String())
	admin = caller
	pendingAdmin = nil
}

// CancelGovernance votes to drop every scheduled attester or admin change.
// The admin cancels alone; otherwise threshold current attesters must agree,
// so a stolen admin key cannot quietly replace the attesters (they see the
// event and cancel) and one rogue attester cannot block its own removal.
func CancelGovernance(cur realm) {
	caller := cur.Previous().Address()
	if pendingSet == nil && pendingAdmin == nil {
		panic("keys: nothing scheduled")
	}
	if caller != admin {
		mustAttester(caller)
		if has(cancelVotes, caller) {
			panic("keys: already voted to cancel")
		}
		cancelVotes = append(cancelVotes, caller)
		count := countCurrent(cancelVotes)
		event("CancelVote", "by", caller.String(), "votes", strconv.Itoa(count))
		if count < threshold {
			return
		}
	}
	pendingSet = nil
	pendingAdmin = nil
	cancelVotes = nil
	event("GovernanceCancelled", "by", caller.String())
}

// Threshold, Attesters, Admin and Paused expose the current trust settings.
func Threshold() int { return threshold }

func Attesters() []address {
	out := make([]address, len(attesters))
	copy(out, attesters)
	return out
}

func Admin() address { return admin }

func Paused() bool { return paused }

func get(kid string) *Key {
	v := keys.Get(kid)
	if v == nil {
		return nil
	}
	return v.(*Key)
}

func hasProposal(kid string) bool {
	found := false
	proposals.Iterate(kid+"/", kid+"0", func(_ string, _ any) bool {
		found = true
		return true
	})
	return found
}

// pairID names a (kid, modulus) pair. "/" sorts below every hex digit, so all
// proposals for one kid sit together in the tree.
func pairID(kid string, n []byte) string {
	return kid + "/" + fingerprint(n)
}

// fingerprint is the first 16 bytes of SHA-256 of the modulus, in hex.
func fingerprint(n []byte) string {
	h := sha256.Sum256(n)
	return hex.EncodeToString(h[:16])
}

// countCurrent counts the addresses that are attesters right now.
func countCurrent(list []address) int {
	n := 0
	for _, a := range list {
		if has(attesters, a) {
			n++
		}
	}
	return n
}

// mustKid allows the characters Google's kids use (hex today), so a kid can
// never carry markdown, quotes or a "/" into the page or the pair IDs.
func mustKid(kid string) {
	if kid == "" || len(kid) > maxKidLen {
		panic("keys: kid must be 1 to 128 bytes")
	}
	for i := 0; i < len(kid); i++ {
		c := kid[i]
		ok := c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c == '-' || c == '_' || c == '.'
		if !ok {
			panic("keys: kid may hold only letters, digits, '-', '_' and '.'")
		}
	}
}

// cleanReason keeps a reason to one line of printable text, at most 280 bytes.
func cleanReason(s string) string {
	var b strings.Builder
	for _, r := range s {
		if r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0) {
			r = ' '
		}
		if b.Len()+len(string(r)) > maxReason {
			break
		}
		b.WriteRune(r)
	}
	return strings.TrimSpace(b.String())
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

func joinAddrs(list []address) string {
	parts := make([]string, len(list))
	for i, a := range list {
		parts[i] = a.String()
	}
	return strings.Join(parts, ",")
}

// event emits a chain event for indexers and keeps a short text log for the
// page. The log is a tree, so each entry is one small write, and only the
// last maxLog entries are kept.
func event(typ string, attrs ...string) {
	chain.Emit(typ, attrs...)
	line := fmtTime(time.Now().Unix()) + " " + typ
	for i := 0; i+1 < len(attrs); i += 2 {
		line += " " + attrs[i] + "=" + attrs[i+1]
	}
	logSeq++
	logs.Set(seqKey(logSeq), line)
	if logSeq > maxLog {
		logs.Remove(seqKey(logSeq - maxLog))
	}
}

func seqKey(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func fmtTime(t int64) string {
	return time.Unix(t, 0).UTC().Format("2006-01-02 15:04 UTC")
}
