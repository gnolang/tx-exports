// Package delegation models scoped, expiring authorizations with a spend allowance.
package delegation

import "gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/validation/v1"

type Grant struct {
	subject   address
	scope     string
	remaining int64
	starts    int64
	expires   int64
	revoked   bool
}

func New(subject address, scope string, limit, starts, expires int64) (Grant, bool) {
	if !subject.IsValid() || !validation.ID(scope) || limit < 0 || starts < 0 || expires <= starts {
		return Grant{}, false
	}
	return Grant{subject: subject, scope: scope, remaining: limit, starts: starts, expires: expires}, true
}

func (g Grant) Remaining() int64 {
	return g.remaining
}

func (g Grant) Allows(subject address, scope string, cost, now int64) bool {
	return !g.revoked && g.scope != "" && g.scope == scope && g.subject == subject &&
		now >= g.starts && now < g.expires && cost >= 0 && cost <= g.remaining
}

// Spend returns updated state for the caller to persist in its realm.
func (g Grant) Spend(subject address, scope string, amount, now int64) (Grant, bool) {
	if amount <= 0 || !g.Allows(subject, scope, amount, now) {
		return g, false
	}
	g.remaining -= amount
	return g, true
}

func (g Grant) Revoke() Grant {
	g.revoked = true
	return g
}
