// F04D3C.1 — LAB ONLY. No allocation, debit, claim, LAB spend or role setter.
package droveo_onyx

import (
    "chain"
    "errors"
    "strconv"
    "time"
)

const (
    settlementRealmPath = "gno.land/r/g1hmhtqrufkggfqt30quscu0a6wna0p75vwtqhpn/droveo_onyx"
    settlementSubmitter address = "g1xktx56x7ar4k8f74r6g3vs92pjhk22p9araxlm"
    settlementReviewer address = "g1rvp08ll9j9fk8s68cpp5aw4v696sdvqk8uzh22"
    settlementDraft int64 = 1
    settlementSealed int64 = 2
    settlementApproved int64 = 3
    settlementFinalized int64 = 4
    settlementRejected int64 = 5
)

type settlementWindowRecord struct {
    slot int64
    startUTC int64
    startRevision int64
    revision int64
    status int64
    awardCount int64
    totals [5]int64
    submitter address
    reviewer address
    reviewRef string
    finalizedAtUTC int64
}

// Current revision points to immutable historical keys, never an alias to an award.
var settlementCurrent = make(map[int64]int64)
var settlementHistory = make(map[string]settlementWindowRecord)

func settlementKey(slot, revision int64) string {
    return strconv.Itoa(int(slot))+":"+strconv.Itoa(int(revision))
}

func settlementRolesValid(escrow address) bool {
    return escrow != address("") && settlementSubmitter != address("") && settlementReviewer != address("") && settlementSubmitter != settlementReviewer && settlementSubmitter != escrow && settlementReviewer != escrow && settlementSubmitter != testGenesisOwner && settlementReviewer != testGenesisOwner
}

func settlementRoleAllowed(actor address, path string, role address, escrow address) bool {
    return settlementRolesValid(escrow) && path == "" && (role == settlementSubmitter || role == settlementReviewer) && actor == role
}

// Pure eligibility helper. Production calls it only with state and chain time.
func settlementSlotEligible(start, now, next, slot int64) bool {
    return scheduleValidStart(start) && next >= 0 && next <= scheduleTotalHours && slot >= 0 && slot < scheduleTotalHours && slot < next && slot < scheduleCompletedHours(start, now)
}

func settlementCurrentWindow(slot int64) (settlementWindowRecord, bool) {
    rev := settlementCurrent[slot]
    if rev == 0 { return settlementWindowRecord{}, false }
    w, ok := settlementHistory[settlementKey(slot, rev)]
    return w, ok
}

func settlementNextRevision(slot int64) (int64, error) {
    rev := settlementCurrent[slot]
    if rev == 0 { return 1, nil }
    old, ok := settlementCurrentWindow(slot)
    if !ok || old.slot != slot || old.revision != rev || old.startUTC != effectiveStartUTC || old.startRevision != startRevision || old.status != settlementRejected || rev < 1 || rev == 9223372036854775807 {
        return 0, errors.New("settlement revision unavailable")
    }
    return rev+1, nil
}

func OpenSettlement(cur realm, slot int64) error {
    if !cur.IsCurrent() || cur.PkgPath() != settlementRealmPath { return errors.New("invalid settlement realm") }
    escrow := cur.Address()
    previous := cur.Previous()
    if !settlementRoleAllowed(previous.Address(), previous.PkgPath(), settlementSubmitter, escrow) { return errors.New("settlement submitter direct account required") }
    now := time.Now().Unix()
    if !settlementSlotEligible(effectiveStartUTC, now, protectedNextSlot, slot) { return errors.New("settlement slot not eligible") }
    if !settlementMonetaryValid(escrow) { return errors.New("settlement monetary invariant") }
    rev, err := settlementNextRevision(slot)
    if err != nil { return err }
    key := settlementKey(slot, rev)
    if _, exists := settlementHistory[key]; exists { return errors.New("settlement history conflict") }
    w := settlementWindowRecord{slot:slot, startUTC:effectiveStartUTC, startRevision:startRevision, revision:rev, status:settlementDraft, submitter:previous.Address()}
    settlementHistory[key] = w
    settlementCurrent[slot] = rev
    chain.Emit("DroveoSettlementOpened", "schema", "1", "token", TokenID(), "start_utc", strconv.Itoa(int(effectiveStartUTC)), "slot", strconv.Itoa(int(slot)), "revision", strconv.Itoa(int(rev)), "submitter", string(previous.Address()), "executed_at_utc", strconv.Itoa(int(now)))
    return nil
}
