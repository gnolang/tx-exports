package breakit

import (
	"chain"
	"chain/runtime"

	"gno.land/p/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/rule"
)

// Commit stores a seal: hex(sha256(rule.SealMessage(...))) made with the
// caller's own address, so a copied seal is useless to anyone else.
// Make the seal locally (BreakIt Studio or gno run), never through a
// public node query, or the input leaks.
func Commit(cur realm, id uint64, seal string) {
	b := getBounty(id)
	if b.status != StatusOpen {
		panic("bounty is not open for new seals")
	}
	if !rule.ValidSeal(seal) {
		panic("seal must be 64 lowercase hex characters")
	}
	if b.seals.Has(seal) {
		panic("seal already exists")
	}
	hunter := cur.Previous().Address()
	hk := hunter.String()
	open := 0
	if v := b.openSeals.Get(hk); v != nil {
		open = v.(int)
	}
	if open >= MaxOpenSealsPerHunter {
		panic("too many open seals on this bounty, reveal one first")
	}
	b.seals.Set(seal, &sealRec{hunter: hunter, height: height()})
	b.openSeals.Set(hk, open+1)
	b.sealCount++
	chain.Emit("Sealed", "id", utoa(id), "hunter", hk, "seal", seal)
}

// Reveal opens the caller's seal in a later block and runs the check.
// Returns "held" if the rule held, "broken" if this reveal is now the
// provisional winner. A later seal that also breaks the rule while an
// earlier one is settling reverts, leaving the seal in place.
func Reveal(cur realm, id uint64, input, saltHex string) string {
	b := getBounty(id)
	if b.status == StatusBroken {
		panic("bounty is already broken and paid")
	}
	if len(input) < 1 || len(input) > b.maxInput {
		panic("input size out of range for this bounty")
	}
	if !rule.ValidSalt(saltHex) {
		panic("salt must be 64 lowercase hex characters")
	}
	hunter := cur.Previous().Address()
	hk := hunter.String()
	seal := rule.SealHash(runtime.ChainID(), HubPath, id, hk, input, saltHex)
	v := b.seals.Get(seal)
	if v == nil {
		panic("no matching seal for this caller, input and salt")
	}
	rec := v.(*sealRec)
	if rec.hunter != hunter {
		panic("seal belongs to another address")
	}
	now := height()
	if rec.height >= now {
		panic("reveal must be in a later block than the seal")
	}
	broke, crashed := runCheck(b.check, input)
	isBreak := broke || (crashed && b.crashCounts)
	if isBreak && b.status == StatusSettling && rec.height >= b.provisional.sealHeight {
		// checked before any state changes; the tx reverts and the seal stays
		panic("an earlier or same-block seal already proved this")
	}

	// consume the seal (this also frees the hunter's storage deposit)
	b.seals.Remove(seal)
	b.sealCount--
	if ov := b.openSeals.Get(hk); ov != nil {
		if n := ov.(int) - 1; n > 0 {
			b.openSeals.Set(hk, n)
		} else {
			b.openSeals.Remove(hk)
		}
	}

	if !isBreak {
		b.heldCount++
		chain.Emit("RevealHeld", "id", utoa(id), "hunter", hk)
		return "held"
	}
	f := &finding{hunter: hunter, sealHeight: rec.height, revealHeight: now, input: input, crashed: crashed}
	if b.status == StatusOpen {
		b.status = StatusSettling
		b.settleAt = now + SettleWindowBlocks
	}
	b.provisional = f // first break, or a strictly earlier seal taking priority
	chain.Emit("RevealBroke", "id", utoa(id), "hunter", hk, "sealHeight", itoa(rec.height), "settleAt", itoa(b.settleAt))
	return "broken"
}

// runCheck calls the stored check and catches a crash. A check from a
// /p/ package has no realm boundary, so recover works and a crash can
// count as a break when the bounty says so. A check declared in an /r/
// realm runs under that realm, and its panic aborts the whole tx.
func runCheck(c rule.Check, in string) (broken, crashed bool) {
	defer func() {
		if r := recover(); r != nil {
			broken = false
			crashed = true
		}
	}()
	return c(in), false
}

// Settle pays a broken bounty's whole pot to the earliest sealed finder,
// once the settle window has ended. Anyone can call it.
func Settle(cur realm, id uint64) int64 {
	b := getBounty(id)
	if b.status != StatusSettling {
		panic("bounty is not settling")
	}
	now := height()
	if now < b.settleAt {
		panic("settle window has not ended")
	}
	amt := b.pot
	w := b.provisional
	// state first, then the transfer
	b.status = StatusBroken
	b.winner = w
	b.provisional = nil
	b.paid = amt
	b.paidHeight = now
	b.pot = 0
	totalHeld -= amt
	totalPaid += amt
	brokenCount++
	send(cur, w.hunter, amt)
	chain.Emit("Settled", "id", utoa(id), "winner", w.hunter.String(), "amount", itoa(amt))
	return amt
}

// PruneSeals deletes up to max leftover seals on a broken bounty. The
// caller gets back the storage deposit those seals held; this is the
// documented cleanup reward.
func PruneSeals(cur realm, id uint64, max int) int {
	b := getBounty(id)
	if b.status != StatusBroken {
		panic("only broken bounties can be pruned")
	}
	if max < 1 || max > 100 {
		panic("max must be 1 to 100")
	}
	keys := []string{}
	b.seals.Iterate("", "", func(k string, _ any) bool {
		keys = append(keys, k)
		return len(keys) >= max
	})
	for _, k := range keys {
		b.seals.Remove(k)
		b.sealCount--
	}
	if b.sealCount == 0 {
		b.openSeals = avlNew()
	}
	return len(keys)
}
