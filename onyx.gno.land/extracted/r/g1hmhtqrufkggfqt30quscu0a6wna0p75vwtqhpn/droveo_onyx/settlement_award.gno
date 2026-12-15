// F04D3C.2A: lab-only registration. No allocation, claim, or LAB spending.
package droveo_onyx

import (
	"chain"
	"errors"
	"strconv"
	"time"
)

type settlementAwardRecord struct {
	awardID         string
	proofID         string
	rewardComponent string
	slot            int64
	revision        int64
	pool            int64
	beneficiary     address
	amount          int64
	paid            bool
	paidAtUTC       int64
}
type settlementAwardRef struct {
	slot     int64
	revision int64
	awardID  string
}

var settlementAwards = make(map[string]settlementAwardRecord)
var settlementAwardIndex = make(map[string]settlementAwardRef)

// Only primary reward component is supported. The proof ID itself is the key.
var settlementProofIndex = make(map[string]settlementAwardRef)

func settlementIDValid(id string) bool {
	if len(id) != 64 {
		return false
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}
func settlementAwardKey(ref settlementAwardRef) string {
	return settlementKey(ref.slot, ref.revision) + ":" + ref.awardID
}

// Resolve the immutable revision key directly, never via a mutable award alias.
func settlementIndexAvailable(id string, proof bool) bool {
	ref, ok := settlementAwardIndex[id]
	if proof {
		ref, ok = settlementProofIndex[id]
	}
	if !ok {
		return true
	}
	a, exists := settlementAwards[settlementAwardKey(ref)]
	w, windowExists := settlementHistory[settlementKey(ref.slot, ref.revision)]
	if !exists || !windowExists || a.slot != ref.slot || a.revision != ref.revision || a.awardID != ref.awardID || a.rewardComponent != "primary" || a.paid || w.slot != ref.slot || w.revision != ref.revision || w.startUTC != effectiveStartUTC || w.startRevision != startRevision {
		return false
	}
	if proof {
		if a.proofID != id {
			return false
		}
	} else {
		if a.awardID != id {
			return false
		}
	}
	return w.status == settlementRejected
}

func AppendSettlementAward(cur realm, slot, revision int64, awardID, proofID string, pool int64, beneficiary address, amount int64) error {
	if !cur.IsCurrent() || cur.PkgPath() != settlementRealmPath {
		return errors.New("invalid settlement realm")
	}
	escrow := cur.Address()
	previous := cur.Previous()
	if !settlementRoleAllowed(previous.Address(), previous.PkgPath(), settlementSubmitter, escrow) {
		return errors.New("settlement submitter direct account required")
	}
	now := time.Now().Unix()
	if !settlementSlotEligible(effectiveStartUTC, now, protectedNextSlot, slot) {
		return errors.New("settlement slot not eligible")
	}
	if !settlementMonetaryValid(escrow) {
		return errors.New("settlement monetary invariant")
	}
	w, ok := settlementCurrentWindow(slot)
	if !ok || revision < 1 || w.slot != slot || w.revision != revision || settlementCurrent[slot] != revision || w.startUTC != effectiveStartUTC || w.startRevision != startRevision || w.status != settlementDraft || w.submitter != previous.Address() {
		return errors.New("settlement draft revision required")
	}
	if !settlementIDValid(awardID) || !settlementIDValid(proofID) {
		return errors.New("invalid award or proof id")
	}
	if beneficiary == address("") || beneficiary == escrow || !beneficiary.IsValid() {
		return errors.New("invalid award beneficiary")
	}
	if pool < 0 || pool >= 5 || amount <= 0 {
		return errors.New("invalid pool or amount")
	}
	budget := schedulePoolBudget(slot, pool)
	used := w.totals[pool]
	if used < 0 || used > budget || amount > budget-used || w.awardCount < 0 || w.awardCount == 9223372036854775807 {
		return errors.New("settlement pool budget exceeded")
	}
	if !settlementIndexAvailable(awardID, false) {
		return errors.New("award id already reserved")
	}
	if !settlementIndexAvailable(proofID, true) {
		return errors.New("proof id already reserved")
	}
	ref := settlementAwardRef{slot: slot, revision: revision, awardID: awardID}
	key := settlementAwardKey(ref)
	if _, exists := settlementAwards[key]; exists {
		return errors.New("settlement award history conflict")
	}
	a := settlementAwardRecord{awardID: awardID, proofID: proofID, rewardComponent: "primary", slot: slot, revision: revision, pool: pool, beneficiary: beneficiary, amount: amount}
	// All expected errors checked before writes. Runtime panic rolls back a transaction.
	settlementAwards[key] = a
	settlementAwardIndex[awardID] = ref
	settlementProofIndex[proofID] = ref
	w.totals[pool] += amount
	w.awardCount++
	settlementHistory[settlementKey(slot, revision)] = w
	chain.Emit("DroveoAwardStaged", "schema", "1", "token", TokenID(), "start_utc", strconv.Itoa(int(effectiveStartUTC)), "slot", strconv.Itoa(int(slot)), "revision", strconv.Itoa(int(revision)), "award_id", awardID, "proof_id", proofID, "pool", strconv.Itoa(int(pool)), "beneficiary", string(beneficiary), "amount_atomic", strconv.Itoa(int(amount)), "executed_at_utc", strconv.Itoa(int(now)))
	return nil
}
