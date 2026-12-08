package leash

import (
	"chain/runtime"
	"time"

	lp "gno.land/p/g13dtndr6dkhkljvuaaugss0vugcl4j2mkkz79wf/leashpolicy"
)

// Spend: the agent's only path to the funds (BLUEPRINT §3.8, normative).
// Identity, structural and coin errors panic (tx reverts, state untouched).
// Policy refusals for the authenticated agent RETURN (false, reason) and are recorded.
func Spend(cur realm, mid uint64, to string, amount int64, memo string) (bool, string) {
	// 1. Identity: panics never touch state (tx reverts), so strangers cannot add denials.
	caller := callerUser(cur)
	m := mustGet(mid)
	if caller != m.Agent {
		panic(ErrNotAgent)
	}
	// 2. Ledger-drift guard.
	assertNoCoins()

	now := time.Now()
	// 3. Lazy expiry transition (persisted because we do not panic).
	if m.Status == StatusActive && !now.Before(m.Policy.Expires) {
		setStatus(m, StatusExpired)
		emitSimple("LeashExpired", m)
	}
	// 4. Status gate: not logged (preserves forensic ring), O(1) counter only.
	if m.Status != StatusActive {
		m.BlockedWhilePaused++
		return false, "mandate_" + m.Status.String()
	}

	// 5. Pure policy decision.
	d := lp.Evaluate(m.Policy, m.Spends.Slice(), lp.Request{
		Amount:       amount,
		PayeeAllowed: m.Payees.Has(to),
		Balance:      m.Balance,
		Now:          now,
	})
	clean := lp.Sanitize(memo)
	height := runtime.ChainHeight()

	if !d.OK {
		// 6. Refusal: record, count, maybe trip. NEVER panic here.
		m.TotalDenied++
		m.Log.Push(lp.Attempt{At: now, Height: height, To: address(to), Amount: amount, Memo: clean, OK: false, Reason: d.Reason})
		inWindow := 0
		if lp.CountsTowardTrip(d.Reason) {
			m.Denials.Push(now)
			inWindow = lp.DenialsInWindow(m.Policy, m.Denials.Slice(), now)
		}
		emitDenied(m, to, amount, d.Reason, inWindow)
		if lp.CountsTowardTrip(d.Reason) && inWindow >= m.Policy.TripAfter {
			setStatus(m, StatusPaused)
			m.PauseCause = "tripped"
			m.TrippedAt = now
			emitTripped(m, inWindow)
		}
		return false, string(d.Reason)
	}

	// 7. Approved: effects first...
	m.Balance -= amount
	totalLocked -= amount
	m.TotalSpent += amount
	m.SpendCount++
	m.Spends.Push(lp.SpendRecord{At: now, Amount: amount})
	m.Log.Push(lp.Attempt{At: now, Height: height, To: address(to), Amount: amount, Memo: clean, OK: true, Reason: lp.ReasonOK})
	emitSpend(m, to, amount)
	// ...interaction last.
	pay(cur, address(to), amount)
	return true, string(lp.ReasonOK)
}
