// Package grants is authority that expires and can be taken back.
//
// It exists because every one of the five patterns needs the same question answered — may this
// subject do this thing, now — and five hand-written answers drift apart. The type here is a value:
// a grant is copied, never mutated in place, so a caller cannot revoke somebody else's authority by
// holding a reference to it.
package grants

import "strconv"

const (
	// Active means the grant may be consumed at the height asked about.
	Active = "active"
	// Expired means the expiry height has been reached.
	Expired = "expired"
	// Revoked means the granter took it back before it expired.
	Revoked = "revoked"
)

// Grant is one piece of authority: a subject, a scope, who gave it, when it lapses and whether it
// was taken back.
type Grant struct {
	Subject   address
	Scope     string
	Granter   address
	Expiry    int64
	RevokedAt int64
}

// New records a grant. A grant with no scope, or with no expiry, is refused rather than defaulted:
// an unbounded permission is the failure this package exists to prevent.
func New(subject address, scope string, granter address, expiry int64) Grant {
	if scope == "" {
		panic("a grant needs a scope")
	}
	if expiry <= 0 {
		panic("a grant needs an expiry height above zero")
	}
	return Grant{Subject: subject, Scope: scope, Granter: granter, Expiry: expiry}
}

// Status answers with one of Active, Expired or Revoked. Revocation wins over expiry: a grant taken
// back at height 4 and asked about at height 9 was revoked, not expired, because the earlier fact is
// the one a reader is looking for.
func (g Grant) Status(height int64) string {
	if g.RevokedAt > 0 {
		return Revoked
	}
	if height >= g.Expiry {
		return Expired
	}
	return Active
}

// Consume is the check every caller makes before acting. It panics on anything but Active, and the
// message carries the height that decided, because a refusal without a number cannot be audited.
func (g Grant) Consume(height int64) {
	switch g.Status(height) {
	case Revoked:
		panic("grant was revoked at height " + strconv.FormatInt(g.RevokedAt, 10))
	case Expired:
		panic("grant expired at height " + strconv.FormatInt(g.Expiry, 10))
	}
}

// Revoke returns the same grant with its revocation height set. Revoking twice is refused: the
// second call cannot be a no-op, because a silent success hides the fact that two people believed
// they were revoking the same authority at different heights.
func (g Grant) Revoke(height int64) Grant {
	if height <= 0 {
		panic("a revocation needs a height above zero")
	}
	if g.RevokedAt > 0 {
		panic("grant was already revoked at height " + strconv.FormatInt(g.RevokedAt, 10))
	}
	g.RevokedAt = height
	return g
}

// Same records whether two grants are the same authority, which is what an idempotent caller needs:
// a second grant with the same subject, scope and granter is the same grant, and its expiry is not
// up for renegotiation by a repeat caller.
func (g Grant) Same(other Grant) bool {
	return g.Subject == other.Subject && g.Scope == other.Scope && g.Granter == other.Granter
}
