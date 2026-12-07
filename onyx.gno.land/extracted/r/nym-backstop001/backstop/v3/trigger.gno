package backstop

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nym-backstop001/solvency/v1"
)

// Trigger latches a vault's insolvency (SPEC §7.6). Anyone may call it; it
// succeeds only when Holds/Owes is below the pool's threshold. The latch is
// irreversible, so later donations to the vault cannot undo it. It reads
// only bank state and Backstop's own state: no vault code runs.
func Trigger(cur realm, vault string) {
	l := mustListing(vault)
	p := l.Pool
	if p.Phase != PhaseOpen {
		panic("backstop: pool is not open")
	}
	now := time.Now()
	process(l, now)
	if l.OwesTotal <= 0 {
		panic("backstop: vault owes nothing")
	}
	bps := solvency.BackingBps(holdsOf(vault), l.OwesTotal)
	if bps >= l.Params.ThresholdBps {
		panic("backstop: vault is solvent")
	}

	// All premium counts as earned once the pool closes.
	p.Accrual = solvency.Accrual{}
	p.Phase = PhaseLatched
	p.LatchedAt = now
	p.LatchedHeight = runtime.ChainHeight()
	p.BackingAtLatch = bps
	p.LossBps = solvency.LossBps(bps)

	required := solvency.MulDivUp(p.OutstandingCover, p.LossBps, solvency.BpsDenom)
	tip := min64(TriggerTip, p.Coins/100)
	available := p.Coins - tip
	p.PoolRatioBps = solvency.PoolRatioBps(available, required)
	p.Reserved = min64(required, available)
	p.TipPaid = tip
	by := unsafe.OriginCaller()
	p.TriggeredBy = by
	payOut(cur, p, by, tip)
	l.note("trigger", by, tip, 0)

	chain.Emit("Triggered",
		"vault", vault, "by", by.String(),
		"backingBps", strconv.FormatInt(bps, 10),
		"lossBps", strconv.FormatInt(p.LossBps, 10),
		"poolRatioBps", strconv.FormatInt(p.PoolRatioBps, 10),
		"height", strconv.FormatInt(p.LatchedHeight, 10),
		"tip", strconv.FormatInt(tip, 10))
}

// Claim pays an eligible policy after a latch (SPEC §7.7). Anyone may call
// it; the payout always goes to the policy owner.
func Claim(cur realm, policyID uint64) int64 {
	pol := mustPolicy(policyID)
	l := mustListing(pol.Vault)
	p := l.Pool
	if p.Phase != PhaseLatched {
		panic("backstop: pool has not been triggered")
	}
	if time.Now().After(p.LatchedAt.Add(l.Params.ClaimWindow)) {
		panic("backstop: claim window closed")
	}
	if pol.Claimed {
		panic("backstop: already claimed")
	}
	if pol.ActiveAt.After(p.LatchedAt) || !pol.ExpiresAt.After(p.LatchedAt) {
		panic("backstop: policy was not active at the latch")
	}
	key := pol.Owner.String()
	bal := getInt(l.Ledger, key)
	if l.Snapshots.Has(key) {
		bal = getInt(l.Snapshots, key)
	}
	covered := min64(pol.Cover, bal)
	payout := solvency.Payout(covered, p.LossBps, p.PoolRatioBps)
	payout = min64(payout, p.Reserved)
	p.Reserved -= payout
	// A claimed policy is no longer outstanding (SPEC §7.4). The reserve was
	// fixed at the latch, so this changes no payout; it keeps the figure true.
	p.OutstandingCover = max64(0, p.OutstandingCover-pol.Cover)
	p.Claims++
	p.PaidOut += payout
	pol.Claimed = true
	pol.Payout = payout
	payOut(cur, p, pol.Owner, payout)
	l.note("claim", pol.Owner, payout, policyID)
	chain.Emit("Claimed",
		"vault", pol.Vault, "id", strconv.FormatUint(policyID, 10),
		"owner", key, "payout", strconv.FormatInt(payout, 10))
	return payout
}

// Settle closes the claim window: unclaimed reserve returns to underwriters
// and withdrawals reopen without a capital lock.
func Settle(cur realm, vault string) {
	l := mustListing(vault)
	p := l.Pool
	if p.Phase != PhaseLatched {
		panic("backstop: pool is not latched")
	}
	if !time.Now().After(p.LatchedAt.Add(l.Params.ClaimWindow)) {
		panic("backstop: claim window still open")
	}
	returned := p.Reserved
	p.Reserved = 0
	// Unclaimed policies are void once the pool settles (SPEC §7.7 step 3),
	// so no cover is outstanding. Render shows them as void; no loop needed.
	p.OutstandingCover = 0
	p.Phase = PhaseSettled
	p.SettledHeight = runtime.ChainHeight()
	l.note("settle", unsafe.OriginCaller(), returned, 0)
	chain.Emit("Settled", "vault", vault, "returned", strconv.FormatInt(returned, 10))
}
