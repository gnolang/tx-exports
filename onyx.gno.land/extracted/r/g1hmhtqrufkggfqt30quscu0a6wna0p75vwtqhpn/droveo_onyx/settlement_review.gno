// F04D3C.2B: lab-only seal and review. No finalization, payout or LAB allocation.
package droveo_onyx

import (
	"chain"
	"errors"
	"strconv"
	"time"
)

// Bounded five-pool consistency check. Every staged award has at least one atomic unit.
func settlementReviewTotalsValid(w settlementWindowRecord) bool {
	if w.slot < 0 || w.slot >= scheduleTotalHours || w.awardCount < 0 {
		return false
	}
	var total int64
	for p := int64(0); p < 5; p++ {
		v := w.totals[p]
		if v < 0 || v > schedulePoolBudget(w.slot, p) {
			return false
		}
		total += v // bounded by the single-hour budget
	}
	return (w.awardCount == 0) == (total == 0) && w.awardCount <= total
}

// Common pre-write guards; identities and time are taken only from public entry context.
func settlementReviewWindow(slot, revision, now int64, escrow address) (settlementWindowRecord, error) {
	if !settlementSlotEligible(effectiveStartUTC, now, protectedNextSlot, slot) {
		return settlementWindowRecord{}, errors.New("settlement slot not eligible")
	}
	if !settlementMonetaryValid(escrow) {
		return settlementWindowRecord{}, errors.New("settlement monetary invariant")
	}
	w, ok := settlementCurrentWindow(slot)
	if !ok || revision < 1 || w.slot != slot || w.revision != revision || settlementCurrent[slot] != revision || w.startUTC != effectiveStartUTC || w.startRevision != startRevision || w.submitter != settlementSubmitter {
		return settlementWindowRecord{}, errors.New("settlement current revision required")
	}
	return w, nil
}

func SealSettlement(cur realm, slot, revision int64) error {
	if !cur.IsCurrent() || cur.PkgPath() != settlementRealmPath {
		return errors.New("invalid settlement realm")
	}
	escrow := cur.Address()
	previous := cur.Previous()
	if !settlementRoleAllowed(previous.Address(), previous.PkgPath(), settlementSubmitter, escrow) {
		return errors.New("settlement submitter direct account required")
	}
	now := time.Now().Unix()
	w, err := settlementReviewWindow(slot, revision, now, escrow)
	if err != nil {
		return err
	}
	if w.status != settlementDraft {
		return errors.New("settlement draft required")
	}
	if w.reviewer != address("") || w.reviewRef != "" || w.finalizedAtUTC != 0 || !settlementReviewTotalsValid(w) {
		return errors.New("settlement review invariant")
	}
	w.status = settlementSealed
	settlementHistory[settlementKey(slot, revision)] = w
	chain.Emit("DroveoSettlementSealed", "schema", "1", "token", TokenID(), "start_utc", strconv.Itoa(int(effectiveStartUTC)), "slot", strconv.Itoa(int(slot)), "revision", strconv.Itoa(int(revision)), "award_count", strconv.Itoa(int(w.awardCount)), "entitlement_p0_atomic", strconv.Itoa(int(w.totals[0])), "entitlement_p1_atomic", strconv.Itoa(int(w.totals[1])), "entitlement_p2_atomic", strconv.Itoa(int(w.totals[2])), "entitlement_p3_atomic", strconv.Itoa(int(w.totals[3])), "entitlement_p4_atomic", strconv.Itoa(int(w.totals[4])), "executed_at_utc", strconv.Itoa(int(now)))
	return nil
}

func ReviewSettlement(cur realm, slot, revision int64, accept bool, reviewRef string) error {
	if !cur.IsCurrent() || cur.PkgPath() != settlementRealmPath {
		return errors.New("invalid settlement realm")
	}
	escrow := cur.Address()
	previous := cur.Previous()
	if !settlementRoleAllowed(previous.Address(), previous.PkgPath(), settlementReviewer, escrow) {
		return errors.New("settlement reviewer direct account required")
	}
	now := time.Now().Unix()
	w, err := settlementReviewWindow(slot, revision, now, escrow)
	if err != nil {
		return err
	}
	if w.status != settlementSealed && (accept || w.status != settlementDraft) {
		return errors.New("settlement review state invalid")
	}
	if !settlementIDValid(reviewRef) {
		return errors.New("invalid settlement review ref")
	}
	if w.reviewer != address("") || w.reviewRef != "" || w.finalizedAtUTC != 0 || !settlementReviewTotalsValid(w) {
		return errors.New("settlement review invariant")
	}
	decision := "REJECTED"
	w.status = settlementRejected
	if accept {
		decision = "APPROVED"
		w.status = settlementApproved
	}
	w.reviewer = previous.Address()
	w.reviewRef = reviewRef
	settlementHistory[settlementKey(slot, revision)] = w
	chain.Emit("DroveoSettlementReviewed", "schema", "1", "token", TokenID(), "start_utc", strconv.Itoa(int(effectiveStartUTC)), "slot", strconv.Itoa(int(slot)), "revision", strconv.Itoa(int(revision)), "decision", decision, "reviewer", string(w.reviewer), "review_ref", w.reviewRef, "executed_at_utc", strconv.Itoa(int(now)))
	return nil
}
