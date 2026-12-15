// F04D3C2C3B: additive read-only economic views, schema 1.
package droveo_onyx

import (
	"chain"
	"errors"
	"time"
)

type SettlementWindowView struct {
	SchemaVersion                                               int64
	TokenID                                                     string
	StartUTC, StartRevision, Slot, Revision, Status, AwardCount int64
	BudgetAtomic, EntitlementAtomic                             [5]int64
	Submitter, Reviewer                                         address
	ReviewRef                                                   string
	FinalizedAtUTC                                              int64
	Funded                                                      bool
}
type SettlementAwardView struct {
	SchemaVersion, StartUTC, StartRevision, Slot, Revision, Pool, WindowStatus int64
	TokenID, AwardID, ProofID, RewardComponent                                 string
	Beneficiary                                                                address
	AmountAtomic                                                               int64
	CurrentRevision, Funded, Paid                                              bool
	PaidAtUTC                                                                  int64
}
type SettlementPoolView struct {
	SchemaVersion, StartUTC, StartRevision, Pool                          int64
	TokenID                                                               string
	EmittedAtomic, FinalizedBudgetAtomic, FinalizedEntitlementAtomic      int64
	PaidClaimsAtomic, OutstandingAtomic, LABReservedAtomic, PaidLABAtomic int64
	UnfinalizedAtomic, RequiredReserveAtomic                              int64
}
type SettlementAccountingView struct {
	SchemaVersion, StartUTC, StartRevision                                    int64
	TokenID                                                                   string
	EscrowAddress                                                             address
	MintedSlots, FinalizedWindows                                             int64
	LifetimeCapAtomic, GenesisAtomic, ScheduledCapAtomic                      int64
	LifetimeMintedAtomic, TotalBurnedAtomic, TotalSupplyAtomic                int64
	EmittedAtomic, FinalizedBudgetAtomic, FinalizedEntitlementAtomic          int64
	PaidClaimsAtomic, OutstandingAtomic, LABReservedAtomic, PaidLABAtomic     int64
	UnfinalizedAtomic, RequiredReserveAtomic, EscrowAtomic, UnsolicitedAtomic int64
}

func settlementReadIdentity(escrow address) bool {
	return genesisDone && token != nil && ledger != nil && escrow.IsValid() && settlementRolesValid(escrow) && scheduleValidStart(effectiveStartUTC) && startRevision >= 0 && protectedNextSlot >= 0 && protectedNextSlot <= scheduleTotalHours
}

func settlementReadWindowRecord(slot, rev, now int64, escrow address) (settlementWindowRecord, bool) {
	if !settlementReadIdentity(escrow) || rev < 1 || !settlementSlotEligible(effectiveStartUTC, now, protectedNextSlot, slot) {
		return settlementWindowRecord{}, false
	}
	w, ok := settlementHistory[settlementKey(slot, rev)]
	if !ok || w.slot != slot || w.revision != rev || w.startUTC != effectiveStartUTC || w.startRevision != startRevision || w.submitter != settlementSubmitter || !settlementReviewTotalsValid(w) {
		return settlementWindowRecord{}, false
	}
	switch w.status {
	case settlementDraft, settlementSealed:
		if w.reviewer != address("") || w.reviewRef != "" {
			return settlementWindowRecord{}, false
		}
	case settlementApproved, settlementRejected, settlementFinalized:
		if w.reviewer != settlementReviewer || !settlementIDValid(w.reviewRef) {
			return settlementWindowRecord{}, false
		}
	default:
		return settlementWindowRecord{}, false
	}
	if w.status == settlementFinalized {
		if w.finalizedAtUTC <= 0 || w.finalizedAtUTC > now || !settlementSlotEligible(w.startUTC, w.finalizedAtUTC, protectedNextSlot, slot) {
			return settlementWindowRecord{}, false
		}
	} else if w.finalizedAtUTC != 0 {
		return settlementWindowRecord{}, false
	}
	return w, true
}

func SettlementWindow(slot int64) (SettlementWindowView, error) {
	if slot < 0 || slot >= scheduleTotalHours {
		return SettlementWindowView{}, errors.New("INVALID_INPUT")
	}
	rev, exists := settlementCurrent[slot]
	if !exists {
		return SettlementWindowView{}, errors.New("ABSENT")
	}
	escrow := chain.PackageAddress(settlementRealmPath)
	w, ok := settlementReadWindowRecord(slot, rev, time.Now().Unix(), escrow)
	if !ok {
		return SettlementWindowView{}, errors.New("INCONSISTENT")
	}
	var budget [5]int64
	for p := int64(0); p < 5; p++ {
		budget[p] = schedulePoolBudget(slot, p)
	}
	return SettlementWindowView{SchemaVersion: 1, TokenID: TokenID(), StartUTC: w.startUTC, StartRevision: w.startRevision, Slot: slot, Revision: rev, Status: w.status, AwardCount: w.awardCount, BudgetAtomic: budget, EntitlementAtomic: w.totals, Submitter: w.submitter, Reviewer: w.reviewer, ReviewRef: w.reviewRef, FinalizedAtUTC: w.finalizedAtUTC, Funded: w.status == settlementFinalized}, nil
}

// Validate a single immutable reference, not its proof alias. No recursion.
func settlementReadAwardRecord(ref settlementAwardRef, now int64, escrow address) (settlementAwardRecord, settlementWindowRecord, bool, bool) {
	a, ok := settlementAwards[settlementAwardKey(ref)]
	if !ok || !settlementIDValid(ref.awardID) || a.awardID != ref.awardID || a.slot != ref.slot || a.revision != ref.revision || !settlementIDValid(a.proofID) || a.rewardComponent != "primary" || a.pool < 0 || a.pool >= 5 || a.amount <= 0 || !a.beneficiary.IsValid() || a.beneficiary == escrow {
		return settlementAwardRecord{}, settlementWindowRecord{}, false, false
	}
	w, ok := settlementReadWindowRecord(ref.slot, ref.revision, now, escrow)
	if !ok || w.awardCount < 1 || a.amount > w.totals[a.pool] {
		return settlementAwardRecord{}, settlementWindowRecord{}, false, false
	}
	current, exists := settlementCurrent[ref.slot]
	if !exists || current < ref.revision {
		return settlementAwardRecord{}, settlementWindowRecord{}, false, false
	}
	isCurrent := current == ref.revision
	if !isCurrent {
		if w.status != settlementRejected {
			return settlementAwardRecord{}, settlementWindowRecord{}, false, false
		}
		if _, ok := settlementReadWindowRecord(ref.slot, current, now, escrow); !ok {
			return settlementAwardRecord{}, settlementWindowRecord{}, false, false
		}
	}
	if a.paid {
		if !isCurrent || w.status != settlementFinalized || a.paidAtUTC < w.finalizedAtUTC || a.paidAtUTC > now {
			return settlementAwardRecord{}, settlementWindowRecord{}, false, false
		}
	} else if a.paidAtUTC != 0 {
		return settlementAwardRecord{}, settlementWindowRecord{}, false, false
	}
	return a, w, isCurrent, true
}

func SettlementAward(awardID string) (SettlementAwardView, error) {
	if !settlementIDValid(awardID) {
		return SettlementAwardView{}, errors.New("INVALID_INPUT")
	}
	ref, exists := settlementAwardIndex[awardID]
	if !exists {
		return SettlementAwardView{}, errors.New("ABSENT")
	}
	if ref.awardID != awardID {
		return SettlementAwardView{}, errors.New("INCONSISTENT")
	}
	escrow := chain.PackageAddress(settlementRealmPath)
	now := time.Now().Unix()
	a, w, current, ok := settlementReadAwardRecord(ref, now, escrow)
	if !ok {
		return SettlementAwardView{}, errors.New("INCONSISTENT")
	}
	proof, exists := settlementProofIndex[a.proofID]
	if !exists {
		return SettlementAwardView{}, errors.New("INCONSISTENT")
	}
	if proof != ref {
		if w.status != settlementRejected {
			return SettlementAwardView{}, errors.New("INCONSISTENT")
		}
		target, tw, _, valid := settlementReadAwardRecord(proof, now, escrow)
		if !valid || target.proofID != a.proofID {
			return SettlementAwardView{}, errors.New("INCONSISTENT")
		}
		if tw.status != settlementRejected && settlementAwardIndex[target.awardID] != proof {
			return SettlementAwardView{}, errors.New("INCONSISTENT")
		}
	}
	return SettlementAwardView{SchemaVersion: 1, TokenID: TokenID(), StartUTC: w.startUTC, StartRevision: w.startRevision, Slot: a.slot, Revision: a.revision, Pool: a.pool, WindowStatus: w.status, AwardID: a.awardID, ProofID: a.proofID, RewardComponent: a.rewardComponent, Beneficiary: a.beneficiary, AmountAtomic: a.amount, CurrentRevision: current, Funded: w.status == settlementFinalized, Paid: a.paid, PaidAtUTC: a.paidAtUTC}, nil
}

func SettlementAccounting() (SettlementAccountingView, error) {
	escrow := chain.PackageAddress(settlementRealmPath)
	if !settlementReadIdentity(escrow) {
		return SettlementAccountingView{}, errors.New("INCONSISTENT")
	}
	emitted := schedulePrefixBudget(protectedNextSlot)
	if emitted < 0 || emitted > scheduledCap || lifetimeMinted != genesisAmount+emitted || lifetimeMinted > lifetimeCap || totalBurned < 0 || totalBurned > lifetimeMinted || TotalSupply() != lifetimeMinted-totalBurned {
		return SettlementAccountingView{}, errors.New("INCONSISTENT")
	}
	balance := BalanceOf(escrow)
	if balance < 0 || balance > TotalSupply() {
		return SettlementAccountingView{}, errors.New("INCONSISTENT")
	}
	// Sentinel validates structure only. Never expose its simulated balance.
	structural, ok := settlementAccountingProjection(settlementFinalAccounting, protectedNextSlot, lifetimeCap)
	if !ok {
		return SettlementAccountingView{}, errors.New("INCONSISTENT")
	}
	required := structural.emitted - structural.paidClaims
	if balance < required {
		return SettlementAccountingView{}, errors.New("INSOLVENT")
	}
	v, ok := settlementAccountingProjection(settlementFinalAccounting, protectedNextSlot, balance)
	if !ok {
		return SettlementAccountingView{}, errors.New("INCONSISTENT")
	}
	return SettlementAccountingView{SchemaVersion: 1, TokenID: TokenID(), StartUTC: effectiveStartUTC, StartRevision: startRevision, EscrowAddress: escrow, MintedSlots: protectedNextSlot, FinalizedWindows: settlementFinalAccounting.windows, LifetimeCapAtomic: lifetimeCap, GenesisAtomic: genesisAmount, ScheduledCapAtomic: scheduledCap, LifetimeMintedAtomic: lifetimeMinted, TotalBurnedAtomic: totalBurned, TotalSupplyAtomic: TotalSupply(), EmittedAtomic: v.emitted, FinalizedBudgetAtomic: v.finalized, FinalizedEntitlementAtomic: v.entitlement, PaidClaimsAtomic: v.paidClaims, OutstandingAtomic: v.outstanding, LABReservedAtomic: v.labReserved, PaidLABAtomic: 0, UnfinalizedAtomic: v.unfinalized, RequiredReserveAtomic: required, EscrowAtomic: v.escrow, UnsolicitedAtomic: v.unsolicited}, nil
}

func SettlementPool(pool int64) (SettlementPoolView, error) {
	if pool < 0 || pool >= 5 {
		return SettlementPoolView{}, errors.New("INVALID_INPUT")
	}
	a, err := SettlementAccounting()
	if err != nil {
		return SettlementPoolView{}, err
	}
	percentage := schedulePoolBudget(0, pool) * 100 / scheduleHourBudget(0)
	product := a.EmittedAtomic * percentage // bounded by scheduledCap*30
	if product%100 != 0 {
		return SettlementPoolView{}, errors.New("INCONSISTENT")
	}
	e := product / 100
	b := settlementFinalAccounting.pools[pool]
	u := e - b.budget
	if u < 0 || u+b.outstanding+b.labReserved != e-b.paidClaims {
		return SettlementPoolView{}, errors.New("INCONSISTENT")
	}
	return SettlementPoolView{SchemaVersion: 1, TokenID: a.TokenID, StartUTC: a.StartUTC, StartRevision: a.StartRevision, Pool: pool, EmittedAtomic: e, FinalizedBudgetAtomic: b.budget, FinalizedEntitlementAtomic: b.entitlement, PaidClaimsAtomic: b.paidClaims, OutstandingAtomic: b.outstanding, LABReservedAtomic: b.labReserved, PaidLABAtomic: b.paidLAB, UnfinalizedAtomic: u, RequiredReserveAtomic: e - b.paidClaims}, nil
}
