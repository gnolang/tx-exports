// F04D3C.2C.2 - local synthetic claims only; no LAB spending.
package droveo_onyx

import (
	"chain"
	"errors"
	"strconv"
	"time"
)

// Shared monetary gate for every settlement transition, including after a claim.
func settlementMonetaryValid(escrow address) bool {
	emitted := schedulePrefixBudget(protectedNextSlot)
	if !genesisDone || token == nil || ledger == nil || !escrow.IsValid() || emitted < 0 || lifetimeMinted != genesisAmount+emitted || totalBurned < 0 || totalBurned > lifetimeMinted || token.TotalSupply() != lifetimeMinted-totalBurned {
		return false
	}
	balance := BalanceOf(escrow)
	if balance > token.TotalSupply() {
		return false
	}
	_, ok := settlementAccountingProjection(settlementFinalAccounting, protectedNextSlot, balance)
	return ok
}

func settlementClaimPlan(a settlementFinalAccount, pool, amount, nextSlot, balance int64) (settlementFinalAccount, bool) {
	if _, ok := settlementAccountingProjection(a, nextSlot, balance); !ok || pool < 0 || pool >= 5 || amount <= 0 || amount > balance {
		return settlementFinalAccount{}, false
	}
	p := a.pools[pool]
	if amount > p.outstanding {
		return settlementFinalAccount{}, false
	}
	p.outstanding -= amount
	p.paidClaims += amount // bounded by entitlement, checked before addition
	a.pools[pool] = p
	if _, ok := settlementAccountingProjection(a, nextSlot, balance-amount); !ok {
		return settlementFinalAccount{}, false
	}
	return a, true
}

func ClaimSettlementAward(cur realm, awardID string) error {
	if !cur.IsCurrent() || cur.PkgPath() != settlementRealmPath {
		return errors.New("invalid settlement realm")
	}
	if !cur.Previous().Address().IsValid() {
		return errors.New("invalid settlement caller")
	}
	if !settlementIDValid(awardID) {
		return errors.New("invalid award id")
	}
	escrow := cur.Address()
	if !settlementMonetaryValid(escrow) {
		return errors.New("settlement monetary invariant")
	}
	ref, exists := settlementAwardIndex[awardID]
	if !exists {
		return errors.New("settlement award absent")
	}
	key := settlementAwardKey(ref)
	a, exists := settlementAwards[key]
	if !exists || ref.awardID != awardID || a.awardID != awardID || a.slot != ref.slot || a.revision != ref.revision || a.rewardComponent != "primary" || !settlementIDValid(a.proofID) || settlementProofIndex[a.proofID] != ref || a.pool < 0 || a.pool >= 5 || a.amount <= 0 || !a.beneficiary.IsValid() || a.beneficiary == escrow {
		return errors.New("settlement award invariant")
	}
	now := time.Now().Unix()
	w, err := settlementReviewWindow(a.slot, a.revision, now, escrow)
	if err != nil {
		return err
	}
	if w.status != settlementFinalized {
		return errors.New("settlement finalized revision required")
	}
	if w.reviewer != settlementReviewer || !settlementRolesValid(escrow) || !settlementIDValid(w.reviewRef) || w.finalizedAtUTC <= 0 || w.finalizedAtUTC > now || !settlementReviewTotalsValid(w) || a.amount > w.totals[a.pool] {
		return errors.New("settlement award invariant")
	}
	if a.paid {
		return errors.New("settlement award already paid")
	}
	if a.paidAtUTC != 0 {
		return errors.New("settlement award invariant")
	}
	balance, recipient := BalanceOf(escrow), BalanceOf(a.beneficiary)
	supply, minted, burned, next := TotalSupply(), lifetimeMinted, totalBurned, protectedNextSlot
	if recipient < 0 || recipient > supply || a.amount > supply-recipient {
		return errors.New("settlement recipient invariant")
	}
	plan, ok := settlementClaimPlan(settlementFinalAccounting, a.pool, a.amount, next, balance)
	if !ok {
		return errors.New("settlement claim accounting invariant")
	}
	// All expected denials above; no external callbacks and no caller-selected amount/recipient.
	a.paid = true
	a.paidAtUTC = now
	settlementAwards[key] = a
	settlementFinalAccounting = plan
	if err := ledger.Transfer(escrow, a.beneficiary, a.amount); err != nil {
		panic("settlement claim transfer failed")
	}
	if settlementAwards[key] != a || settlementFinalAccounting != plan || settlementHistory[settlementKey(a.slot, a.revision)] != w || settlementCurrent[a.slot] != a.revision || settlementAwardIndex[awardID] != ref || settlementProofIndex[a.proofID] != ref || BalanceOf(escrow) != balance-a.amount || BalanceOf(a.beneficiary) != recipient+a.amount || TotalSupply() != supply || lifetimeMinted != minted || totalBurned != burned || protectedNextSlot != next || !settlementMonetaryValid(escrow) {
		panic("settlement claim post-write invariant")
	}
	chain.Emit("DroveoClaimPaid", "schema", "1", "token", TokenID(), "start_utc", strconv.Itoa(int(effectiveStartUTC)), "slot", strconv.Itoa(int(a.slot)), "revision", strconv.Itoa(int(a.revision)), "award_id", a.awardID, "proof_id", a.proofID, "pool", strconv.Itoa(int(a.pool)), "beneficiary", string(a.beneficiary), "amount_atomic", strconv.Itoa(int(a.amount)), "executed_at_utc", strconv.Itoa(int(now)))
	return nil
}
