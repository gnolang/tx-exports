// Package leash — the importable standard for constraining autonomous agents.
// Any realm stores a Leash and calls these functions; the leash defines
// WHO may act, HOW MANY actions, UNTIL which height — with revocation.
// Pure package: no state of its own; state lives in the importing realm.
package leash

// Leash binds one agent to one owner inside one realm.
type Leash struct {
	Owner   address
	Agent   address
	Budget  int   // max actions
	Spent   int
	Expiry  int64 // block height after which the leash is dead
	Revoked bool
}

// New builds a leash owned by owner for agent, valid until height expiry.
func New(owner, agent address, budget int, expiry int64) Leash {
	return Leash{Owner: owner, Agent: agent, Budget: budget, Expiry: expiry}
}

// CanAct reports whether agent may act now (read-only check).
func CanAct(l *Leash, agent address, now int64) bool {
	if l.Revoked {
		return false
	}
	if l.Agent != agent {
		return false
	}
	if now > l.Expiry {
		return false
	}
	if l.Spent >= l.Budget {
		return false
	}
	return true
}

// Spend consumes one action. Returns "" if allowed, else a denial reason.
func Spend(l *Leash, agent address, now int64) string {
	if !CanAct(l, agent, now) {
		if l.Revoked {
			return "leash: revoked"
		}
		if l.Agent != agent {
			return "leash: wrong agent"
		}
		if now > l.Expiry {
			return "leash: expired"
		}
		return "leash: budget spent"
	}
	l.Spent++
	return ""
}

// Revoke kills the leash immediately. Owner only.
func Revoke(l *Leash, caller address) string {
	if l.Owner != caller {
		return "leash: only owner"
	}
	l.Revoked = true
	return ""
}

// Left returns remaining actions (0 if revoked or expired).
func Left(l *Leash, now int64) int {
	if l.Revoked || now > l.Expiry {
		return 0
	}
	return l.Budget - l.Spent
}

// Denied maps a leash to its current denial reason (for renders).
func Denied(l *Leash, now int64) string {
	if l.Revoked {
		return "revoked"
	}
	if now > l.Expiry {
		return "expired"
	}
	if l.Spent >= l.Budget {
		return "budget spent"
	}
	return ""
}
