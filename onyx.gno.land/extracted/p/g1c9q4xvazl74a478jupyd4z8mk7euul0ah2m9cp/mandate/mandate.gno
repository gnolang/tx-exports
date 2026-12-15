// Package mandate is IronSeal Layer 2: pure capability and guard library.
//
// It is stateless. It never imports a realm. Every authority decision is
// made from a live realm capability checked with IsCurrent(), or from a
// canonical concrete type checked with a type switch. Sealing by an
// unexported marker method is NOT used as a security boundary, because
// embedding bypasses it in Gno.
package mandate

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
)

// Require panics with msg when cond is false. In Gno, returning an error
// does not roll back state, so security invariants validate first and
// panic to abort the whole transaction.
func Require(cond bool, msg string) {
	if !cond {
		panic("ironseal: " + msg)
	}
}

// HashText returns the hex sha256 of text. Seals bind to this hash, so a
// changed source or invariant statement no longer matches its seal.
func HashText(text string) string {
	sum := sha256.Sum256([]byte(text))
	return hex.EncodeToString(sum[:])
}

// IsHash reports whether s is a 64-char lowercase hex sha256 digest.
func IsHash(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// RequireCurrentCaller derives caller identity from a live crossing
// frame. Threat Class 2 defense: identity never comes from a raw
// address argument, and a stored stale realm value is refused.
//
// A pure package cannot declare a crossing function, so the realm value
// is a secondary parameter behind a leading int, the documented
// token-style shape for a non-crossing helper.
func RequireCurrentCaller(_ int, rlm realm) address {
	if !rlm.IsCurrent() {
		panic("ironseal: stale or non-current realm capability")
	}
	return rlm.Previous().Address()
}

// RequireUserCaller is RequireCurrentCaller plus the payment guard:
// only a direct user call may attach coins that actually arrive here.
// IsUser() is not enough, because a user-run ephemeral realm can attach
// -send and spend it elsewhere, leaving OriginSend describing a phantom
// payment.
func RequireUserCaller(_ int, rlm realm) address {
	caller := RequireCurrentCaller(0, rlm)
	if !rlm.Previous().IsUserCall() {
		panic("ironseal: only direct user call accepted")
	}
	return caller
}

// CallerPkgPath returns the calling realm's package path, or "" for a
// direct user call, after the IsCurrent() check.
func CallerPkgPath(_ int, rlm realm) string {
	RequireCurrentCaller(0, rlm)
	return rlm.Previous().PkgPath()
}

// Authority is the open interface a realm might accept from callers.
// Accepting it unchecked is Threat Class 3, impl-substitution: a
// hostile implementation can lie, always-approve, or always-deny.
// Boundary functions must gate it with IsCanonicalAuthority.
type Authority interface {
	Kind() string
	Subject() address
}

// MemberAuthority is the canonical authority for a human member.
type MemberAuthority struct {
	subject address
}

func NewMemberAuthority(subject address) *MemberAuthority {
	Require(subject.IsValid(), "invalid member address")
	return &MemberAuthority{subject: subject}
}

func (a *MemberAuthority) Kind() string     { return "member" }
func (a *MemberAuthority) Subject() address { return a.subject }

// ContractAuthority is the canonical authority for a realm acting under
// a mandate. It is constructed by the owning realm from a checked
// caller, never from caller-supplied callbacks. A constructor that took
// an attacker-controlled callback would be Threat Class 4,
// closed-over-authority: canonical type, hostile captured state.
type ContractAuthority struct {
	subject address
	pkgPath string
}

func NewContractAuthority(subject address, pkgPath string) *ContractAuthority {
	Require(subject.IsValid(), "invalid contract address")
	Require(strings.HasPrefix(pkgPath, "gno.land/r/"), "contract authority needs a realm pkgpath")
	return &ContractAuthority{subject: subject, pkgPath: pkgPath}
}

func (a *ContractAuthority) Kind() string     { return "contract" }
func (a *ContractAuthority) Subject() address { return a.subject }
func (a *ContractAuthority) PkgPath() string  { return a.pkgPath }

// IsCanonicalAuthority is the concrete-type switch allowlist. Embedding
// wrappers such as `type Evil struct { Authority }` fail it, which an
// unexported marker method would not guarantee.
func IsCanonicalAuthority(a Authority) bool {
	switch a.(type) {
	case *MemberAuthority, *ContractAuthority:
		return true
	default:
		return false
	}
}

// RequireCanonicalAuthority panics unless a is a canonical authority.
func RequireCanonicalAuthority(a Authority) Authority {
	Require(a != nil, "missing authority")
	Require(IsCanonicalAuthority(a), "non-canonical authority rejected")
	return a
}

// Mandate is a scoped, bounded grant: one agent, one target realm, a
// call budget, and an expiry. Fields are unexported so a foreign realm
// holding a Mandate cannot widen it; getters expose read-only views.
type Mandate struct {
	agent     address
	target    string
	maxCalls  int
	expiresAt int64 // unix seconds
}

func NewMandate(agent address, target string, maxCalls int, expiresAt int64) *Mandate {
	Require(agent.IsValid(), "invalid agent address")
	Require(strings.HasPrefix(target, "gno.land/r/"), "mandate target must be a realm pkgpath")
	Require(maxCalls > 0, "mandate maxCalls must be positive")
	Require(expiresAt > 0, "mandate expiry must be set")
	return &Mandate{agent: agent, target: target, maxCalls: maxCalls, expiresAt: expiresAt}
}

func (m *Mandate) Agent() address   { return m.agent }
func (m *Mandate) Target() string   { return m.target }
func (m *Mandate) MaxCalls() int    { return m.maxCalls }
func (m *Mandate) ExpiresAt() int64 { return m.expiresAt }

// Lease is a work-lease over a Mandate: the consumable, revocable,
// expiring form. The registry stores one Lease per seal and consumes
// one unit per guarded call. Validate-then-mutate: every check runs
// before used is incremented, so a refused call changes nothing.
type Lease struct {
	mandate *Mandate
	used    int
	revoked bool
}

func NewLease(m *Mandate) *Lease {
	Require(m != nil, "lease needs a mandate")
	return &Lease{mandate: m}
}

func (l *Lease) Mandate() *Mandate { return l.mandate }
func (l *Lease) Used() int         { return l.used }
func (l *Lease) Revoked() bool     { return l.revoked }

func (l *Lease) Remaining() int {
	left := l.mandate.maxCalls - l.used
	if left < 0 {
		return 0
	}
	return left
}

// StatusAt classifies the lease at unix time now.
func (l *Lease) StatusAt(now int64) string {
	if l.revoked {
		return "REVOKED"
	}
	if now >= l.mandate.expiresAt {
		return "EXPIRED"
	}
	if l.used >= l.mandate.maxCalls {
		return "EXHAUSTED"
	}
	return "SEALED"
}

// Consume spends one call from the lease for agent acting on target at
// time now, or panics without mutating anything.
func (l *Lease) Consume(agent address, target string, now int64) int {
	Require(!l.revoked, "lease revoked")
	Require(now < l.mandate.expiresAt, "lease expired")
	Require(agent == l.mandate.agent, "agent not under mandate")
	Require(target == l.mandate.target, "target outside mandate scope")
	Require(l.used < l.mandate.maxCalls, "lease call budget exhausted")
	l.used++
	return l.Remaining()
}

// Extend raises the call budget while preserving calls already used.
// Resetting used on extension would let an owner launder an exhausted
// budget back to full, so the count carries over.
func (l *Lease) Extend(extra int) int {
	Require(extra > 0, "extra must be positive")
	Require(!l.revoked, "lease revoked")
	l.mandate = NewMandate(l.mandate.agent, l.mandate.target,
		l.mandate.maxCalls+extra, l.mandate.expiresAt)
	return l.mandate.maxCalls
}

// Revoke ends the lease immediately. Only the registry calls this,
// after checking the revoker is the seal owner.
func (l *Lease) Revoke() {
	l.revoked = true
}
