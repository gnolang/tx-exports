// Package guard is the reusable secure-pattern library for Break the Tavern.
//
// It is the "what good looks like" counterpart to the deliberately
// vulnerable targets: the checks-effects-interactions order and the
// re-entrancy lock that the escrow target omits and the vault target uses.
// Other builders may import it; that is also the retention "adoption"
// criterion the hackathon rewards (another project importing yours).
//
// Path (placeholder — replace g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t with your real g1 address):
//   gno.land/p/g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t/break-the-tavern/guard
package guard

// Lock is a minimal re-entrancy guard. Hold it across an external call
// and release it after; any re-entrant call sees Locked() == true.
type Lock struct {
	held bool
}

// Acquire takes the lock; it reports false if already held.
func (l *Lock) Acquire() bool {
	if l.held {
		return false
	}
	l.held = true
	return true
}

// Release frees the lock.
func (l *Lock) Release() { l.held = false }

// Locked reports whether the lock is held.
func (l *Lock) Locked() bool { return l.held }

// CheckEffectsInteractions is the rule, stated as a doc comment because
// Gno cannot enforce call order at compile time:
//   1. CHECKS: validate caller, amounts, and state first.
//   2. EFFECTS: update all state (balances, flags, shares) next.
//   3. INTERACTIONS: make external calls (payments, cross-realm calls) last.
// A realm that pays before it updates state is vulnerable to re-entrancy;
// a realm that follows this order is not, for that class of attack.
