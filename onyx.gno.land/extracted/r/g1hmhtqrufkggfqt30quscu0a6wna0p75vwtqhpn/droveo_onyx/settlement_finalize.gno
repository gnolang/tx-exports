// F04D3C.2C.1 - LAB ONLY: accounting reservation, never a transfer.
package droveo_onyx

import (
	"chain"
	"errors"
	"strconv"
	"time"
)

type settlementPoolAccount struct {
	budget      int64
	entitlement int64
	outstanding int64
	labReserved int64
	paidClaims  int64
	paidLAB     int64
}
type settlementFinalAccount struct {
	pools   [5]settlementPoolAccount
	windows int64
	budget  int64
}
type settlementAccountingSnapshot struct {
	emitted     int64
	finalized   int64
	entitlement int64
	outstanding int64
	paidClaims int64
	labReserved int64
	unfinalized int64
	unsolicited int64
	escrow      int64
}

var settlementFinalAccounting settlementFinalAccount

// Phase C.2C.2 permits funded claims only. LAB paid must remain zero.
// All additions below are bounded by the schedule cap and five pools.
func settlementAccountingProjection(a settlementFinalAccount, nextSlot, balance int64) (settlementAccountingSnapshot, bool) {
	var v settlementAccountingSnapshot
	emitted := schedulePrefixBudget(nextSlot)
	if emitted < 0 || emitted > scheduledCap || a.windows < 0 || a.windows > nextSlot || a.budget < 0 || a.budget > emitted || balance < 0 || balance > lifetimeCap {
		return v, false
	}
	if (a.windows == 0) != (a.budget == 0) || a.budget < a.windows*scheduleHourBudget(scheduleTotalHours-1) || a.budget > a.windows*scheduleHourBudget(0) {
		return v, false
	}
	for p := int64(0); p < 5; p++ {
		b := a.pools[p]
		// Every slot uses the same exact share. Products remain below int64 maximum.
		share := schedulePoolBudget(0, p)
		// Avoid multiplying atomic values together: use the small integer percentage.
		percentage := share * 100 / scheduleHourBudget(0)
		if b.budget != a.budget*percentage/100 || b.budget < 0 || b.entitlement < 0 || b.entitlement > b.budget || b.labReserved != b.budget-b.entitlement || b.paidClaims < 0 || b.paidClaims > b.entitlement || b.outstanding != b.entitlement-b.paidClaims || b.paidLAB != 0 {
			return settlementAccountingSnapshot{}, false
		}
		v.finalized += b.budget
		v.entitlement += b.entitlement
		v.outstanding += b.outstanding
		v.paidClaims += b.paidClaims
		v.labReserved += b.labReserved
	}
	if v.finalized != a.budget || v.entitlement+v.labReserved != a.budget {
		return settlementAccountingSnapshot{}, false
	}
	v.emitted = emitted
	v.unfinalized = emitted - a.budget
	v.escrow = balance
	if v.paidClaims > emitted || v.unfinalized+v.outstanding+v.labReserved != emitted-v.paidClaims || balance < emitted-v.paidClaims {
		return settlementAccountingSnapshot{}, false
	}
	v.unsolicited = balance - (emitted-v.paidClaims)
	return v, true
}

// A pure, bounded plan; nothing is written before all five pools and the aggregate pass.
func settlementFinalizePlan(a settlementFinalAccount, w settlementWindowRecord, nextSlot, balance int64) (settlementFinalAccount, bool) {
	if _, ok := settlementAccountingProjection(a, nextSlot, balance); !ok || !settlementReviewTotalsValid(w) || w.slot >= nextSlot || w.status != settlementApproved {
		return settlementFinalAccount{}, false
	}
	hour := scheduleHourBudget(w.slot)
	if hour <= 0 || a.windows >= nextSlot || hour > schedulePrefixBudget(nextSlot)-a.budget {
		return settlementFinalAccount{}, false
	}
	a.windows++
	a.budget += hour
	for p := int64(0); p < 5; p++ {
		b := schedulePoolBudget(w.slot, p)
		f := w.totals[p]
		a.pools[p].budget += b
		a.pools[p].entitlement += f
		a.pools[p].outstanding += f
		a.pools[p].labReserved += b - f
	}
	if _, ok := settlementAccountingProjection(a, nextSlot, balance); !ok {
		return settlementFinalAccount{}, false
	}
	return a, true
}

func FinalizeSettlement(cur realm, slot, revision int64) error {
	if !cur.IsCurrent() || cur.PkgPath() != settlementRealmPath {
		return errors.New("invalid settlement realm")
	}
	// No submitter/reviewer privilege is needed, and the caller cannot set amount or recipient.
	if !cur.Previous().Address().IsValid() {
		return errors.New("invalid settlement caller")
	}
	escrow := cur.Address()
	now := time.Now().Unix()
	w, err := settlementReviewWindow(slot, revision, now, escrow)
	if err != nil {
		return err
	}
	if w.status != settlementApproved {
		return errors.New("settlement approved revision required")
	}
	if w.reviewer != settlementReviewer || !settlementIDValid(w.reviewRef) || w.finalizedAtUTC != 0 || !settlementRolesValid(escrow) {
		return errors.New("settlement finalization invariant")
	}
	balance := BalanceOf(escrow)
	supply, minted, burned, nextSlot := TotalSupply(), lifetimeMinted, totalBurned, protectedNextSlot
	if balance > supply {
		return errors.New("settlement accounting invariant")
	}
	plan, ok := settlementFinalizePlan(settlementFinalAccounting, w, nextSlot, balance)
	if !ok {
		return errors.New("settlement accounting invariant")
	}
	// One transaction, no ledger debit, no mint, no callback or external economic authority.
	w.status = settlementFinalized
	w.finalizedAtUTC = now
	key := settlementKey(slot, revision)
	settlementFinalAccounting = plan
	settlementHistory[key] = w
	// Post-write failure must panic, never return a recoverable error.
	if settlementFinalAccounting != plan || settlementHistory[key] != w || BalanceOf(escrow) != balance || TotalSupply() != supply || lifetimeMinted != minted || totalBurned != burned || protectedNextSlot != nextSlot {
		panic("settlement finalization post-write invariant")
	}
	if _, ok := settlementAccountingProjection(settlementFinalAccounting, nextSlot, balance); !ok {
		panic("settlement accounting post-write invariant")
	}
	chain.Emit("DroveoSettlementFinalized",
		"schema", "1", "token", TokenID(), "start_utc", strconv.Itoa(int(effectiveStartUTC)), "slot", strconv.Itoa(int(slot)), "revision", strconv.Itoa(int(revision)), "award_count", strconv.Itoa(int(w.awardCount)),
		"budget_p0_atomic", strconv.Itoa(int(schedulePoolBudget(slot, 0))), "budget_p1_atomic", strconv.Itoa(int(schedulePoolBudget(slot, 1))), "budget_p2_atomic", strconv.Itoa(int(schedulePoolBudget(slot, 2))), "budget_p3_atomic", strconv.Itoa(int(schedulePoolBudget(slot, 3))), "budget_p4_atomic", strconv.Itoa(int(schedulePoolBudget(slot, 4))),
		"entitlement_p0_atomic", strconv.Itoa(int(w.totals[0])), "entitlement_p1_atomic", strconv.Itoa(int(w.totals[1])), "entitlement_p2_atomic", strconv.Itoa(int(w.totals[2])), "entitlement_p3_atomic", strconv.Itoa(int(w.totals[3])), "entitlement_p4_atomic", strconv.Itoa(int(w.totals[4])),
		"lab_p0_atomic", strconv.Itoa(int(schedulePoolBudget(slot, 0)-w.totals[0])), "lab_p1_atomic", strconv.Itoa(int(schedulePoolBudget(slot, 1)-w.totals[1])), "lab_p2_atomic", strconv.Itoa(int(schedulePoolBudget(slot, 2)-w.totals[2])), "lab_p3_atomic", strconv.Itoa(int(schedulePoolBudget(slot, 3)-w.totals[3])), "lab_p4_atomic", strconv.Itoa(int(schedulePoolBudget(slot, 4)-w.totals[4])), "executed_at_utc", strconv.Itoa(int(now)))
	return nil
}
