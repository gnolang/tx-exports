package leash

import (
	"chain/runtime"
	"time"

	"gno.land/p/nt/avl/v0"
	lp "gno.land/p/g13dtndr6dkhkljvuaaugss0vugcl4j2mkkz79wf/leashpolicy"
)

// Create: any direct user call (becomes owner) with exactly one ugnot coin >= MinDeposit.
// Deposit path: AssertOriginCall + IsUserCall + assertSolvent (env-notes §5.1, §5.4).
func Create(cur realm, agent string, perTxCap, windowCap, windowSecs int64, maxTxPerWindow, tripAfter int, ttlSecs int64) uint64 {
	runtime.AssertOriginCall()
	owner := callerUserCall(cur)
	ag := address(agent)
	if !ag.IsValid() {
		panic(ErrBadAgent)
	}
	if ag == owner {
		panic(ErrAgentIsOwner)
	}
	now := time.Now()
	pol, err := lp.NewPolicy(perTxCap, windowCap, windowSecs, maxTxPerWindow, tripAfter, ttlSecs, now)
	if err != nil {
		panic(err)
	}
	amt := depositAmount()
	if amt < MinDeposit {
		panic(ErrMinDeposit)
	}
	id := idGen.Next()
	mid := uint64(id)
	m := &Mandate{
		ID: id, Owner: owner, Agent: ag, Balance: amt, Policy: pol,
		Status: StatusActive, Payees: avl.NewTree(), CreatedAt: now,
	}
	mandates.Set(key(mid), m)
	byOwner.Set(string(owner)+"/"+key(mid), mid)
	byAgent.Set(string(ag)+"/"+key(mid), mid)
	counts[StatusActive]++
	totalLocked += amt
	assertSolvent()
	emitCreated(m, amt)
	return mid
}

// TopUp: owner only, exactly one ugnot coin; status must be active or paused.
// Deposit path: AssertOriginCall + IsUserCall owner check + assertSolvent.
func TopUp(cur realm, mid uint64) {
	runtime.AssertOriginCall()
	m := mustGet(mid)
	if callerUserCall(cur) != m.Owner {
		panic(ErrNotOwner)
	}
	if m.Status != StatusActive && m.Status != StatusPaused {
		panic(ErrBadState)
	}
	amt := depositAmount()
	if m.Balance > maxInt64-amt || totalLocked > maxInt64-amt {
		panic(ErrOverflow)
	}
	m.Balance += amt
	totalLocked += amt
	assertSolvent()
	emitTopUp(m, amt)
}

func AllowPayee(cur realm, mid uint64, payee, label string) {
	m := mustGet(mid)
	mustOwner(cur, m)
	assertNoCoins()
	if m.Status == StatusRevoked {
		panic(ErrBadState)
	}
	p := address(payee)
	if !p.IsValid() {
		panic(ErrBadPayee)
	}
	if p == m.Agent || p == m.Owner || p == cur.Address() {
		panic(ErrPayeeForbidden)
	}
	if !m.Payees.Has(payee) && m.Payees.Size() >= MaxPayees {
		panic(ErrTooManyPayees)
	}
	m.Payees.Set(payee, &Payee{Addr: p, Label: lp.Sanitize(label), AddedAt: time.Now()})
	emitPayee("LeashPayeeAllowed", m, payee)
}

func RemovePayee(cur realm, mid uint64, payee string) {
	m := mustGet(mid)
	mustOwner(cur, m)
	assertNoCoins()
	if !m.Payees.Has(payee) {
		panic(ErrPayeeMissing)
	}
	m.Payees.Remove(payee)
	emitPayee("LeashPayeeRemoved", m, payee)
}

// Pause: owner or agent (agent self-kill-switch). Active -> Paused.
func Pause(cur realm, mid uint64) {
	m := mustGet(mid)
	c := callerUser(cur)
	assertNoCoins()
	cause := ""
	switch c {
	case m.Owner:
		cause = "owner"
	case m.Agent:
		cause = "agent"
	default:
		panic(ErrNotOwnerOrAgent)
	}
	if m.Status != StatusActive {
		panic(ErrBadState)
	}
	setStatus(m, StatusPaused)
	m.PauseCause = cause
	emitPaused(m, cause)
}

// Unpause: owner only. Paused -> Active, clears the denial ring; panics if expired.
func Unpause(cur realm, mid uint64) {
	m := mustGet(mid)
	mustOwner(cur, m)
	assertNoCoins()
	if m.Status != StatusPaused || !time.Now().Before(m.Policy.Expires) {
		panic(ErrBadState)
	}
	m.Denials.Reset()
	m.PauseCause = ""
	setStatus(m, StatusActive)
	emitSimple("LeashUnpaused", m)
}

// Revoke: owner only. Any non-revoked -> Revoked, refunds the balance to the owner.
func Revoke(cur realm, mid uint64) {
	m := mustGet(mid)
	mustOwner(cur, m)
	assertNoCoins()
	if m.Status == StatusRevoked {
		panic(ErrBadState)
	}
	refund := m.Balance
	// effects first
	m.Balance = 0
	totalLocked -= refund
	setStatus(m, StatusRevoked)
	emitRevoked(m, refund)
	// interaction last
	if refund > 0 {
		pay(cur, m.Owner, refund)
	}
}

const maxInt64 int64 = 9223372036854775807
