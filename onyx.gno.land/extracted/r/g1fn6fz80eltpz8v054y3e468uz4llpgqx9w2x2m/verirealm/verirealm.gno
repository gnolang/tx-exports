// Package verirealm implements an on-chain, composable Gno Realm Security Registry,
// peer-verified audit attestation ledger, and ugnot bug-bounty escrow vault built
// strictly to v1.0.0-rc.0 (onyx-1) capability-security standards.
package verirealm

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g1fn6fz80eltpz8v054y3e468uz4llpgqx9w2x2m/verirealm/risk"
)

// AuditRecord stores an immutable security attestation anchored for a Gno realm/package.
type AuditRecord struct {
	ID             int
	TargetPath     string
	Auditor        address
	SourceHash     string
	Score          int
	Grade          string
	Critical       int
	High           int
	Medium         int
	Low            int
	RulesTriggered string
	Summary        string
	BlockHeight    int64
	Endorsements   int
	Disputes       int
	LastDispute    string
}

// BountyPool tracks escrowed ugnot bug-bounty rewards for a specific realm path.
type BountyPool struct {
	TargetPath    string
	Sponsor       address
	EscrowUGNOT   int64
	PaidUGNOT     int64
	PayoutCount   int
	LastPayoutRef string
}

// AuditorProfile tracks Proof-of-Security contribution stats on-chain.
type AuditorProfile struct {
	Address          address
	AuditsSubmitted  int
	EndorsementsWon  int
	DisputesReceived int
	EarnedUGNOT      int64
}

var (
	auditsByID       = avl.NewTree() // padded id -> *AuditRecord
	latestByRealm    = avl.NewTree() // targetPath -> *AuditRecord
	bountiesByRealm  = avl.NewTree() // targetPath -> *BountyPool
	auditorProfiles  = avl.NewTree() // addr.String() -> *AuditorProfile
	voteLedger       = avl.NewTree() // "<auditID>:<voter>" -> string ("endorse"|"dispute")

	nextAuditID      int
	totalEscrowUGNOT int64
	totalPaidUGNOT   int64
)

func padID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func getOrCreateAuditor(addr address) *AuditorProfile {
	key := addr.String()
	if raw := auditorProfiles.Get(key); raw != nil {
		return raw.(*AuditorProfile)
	}
	p := &AuditorProfile{Address: addr}
	auditorProfiles.Set(key, p)
	return p
}

// SubmitAudit anchors a deterministic security scorecard and finding summary on-chain.
// Callable by human auditors via Adena/gnokey or by AI coding agents via gnomcp.
func SubmitAudit(
	cur realm,
	targetPath string,
	sourceHash string,
	critical int,
	high int,
	medium int,
	low int,
	rulesTriggered string,
	summary string,
) int {
	if !cur.IsCurrent() {
		panic("verirealm: invalid realm execution context")
	}

	cleanPath := risk.NormalizeRealmPath(targetPath)
	cleanHash := strings.TrimSpace(sourceHash)
	if len(cleanHash) < 8 || len(cleanHash) > 128 {
		panic("verirealm: sourceHash must be 8..128 chars")
	}
	cleanSummary := strings.TrimSpace(summary)
	if len(cleanSummary) == 0 || len(cleanSummary) > 600 {
		panic("verirealm: summary must be 1..600 chars")
	}
	if critical < 0 || high < 0 || medium < 0 || low < 0 {
		panic("verirealm: finding counts cannot be negative")
	}

	caller := cur.Previous().Address()
	card := risk.Evaluate(critical, high, medium, low, 80)

	nextAuditID++
	rec := &AuditRecord{
		ID:             nextAuditID,
		TargetPath:     cleanPath,
		Auditor:        caller,
		SourceHash:     cleanHash,
		Score:          card.Score,
		Grade:          card.Grade,
		Critical:       card.Critical,
		High:           card.High,
		Medium:         card.Medium,
		Low:            card.Low,
		RulesTriggered: strings.TrimSpace(rulesTriggered),
		Summary:        cleanSummary,
		BlockHeight:    runtime.ChainHeight(),
	}

	auditsByID.Set(padID(rec.ID), rec)
	latestByRealm.Set(cleanPath, rec)

	prof := getOrCreateAuditor(caller)
	prof.AuditsSubmitted++

	chain.Emit(
		"AuditSubmitted",
		"audit_id", strconv.Itoa(rec.ID),
		"target", cleanPath,
		"auditor", caller.String(),
		"score", strconv.Itoa(rec.Score),
		"grade", rec.Grade,
		"source_hash", cleanHash,
	)

	return rec.ID
}

// EndorseAudit records a peer verification vote on an existing audit attestation.
func EndorseAudit(cur realm, auditID int) {
	if !cur.IsCurrent() {
		panic("verirealm: invalid realm execution context")
	}
	raw := auditsByID.Get(padID(auditID))
	if raw == nil {
		panic("verirealm: audit not found")
	}
	rec := raw.(*AuditRecord)
	caller := cur.Previous().Address()
	if caller == rec.Auditor {
		panic("verirealm: cannot self-endorse own audit")
	}

	voteKey := ufmt.Sprintf("%d:%s", auditID, caller.String())
	if voteLedger.Has(voteKey) {
		panic("verirealm: caller already voted on this audit")
	}

	voteLedger.Set(voteKey, "endorse")
	rec.Endorsements++

	prof := getOrCreateAuditor(rec.Auditor)
	prof.EndorsementsWon++

	chain.Emit(
		"AuditEndorsed",
		"audit_id", strconv.Itoa(auditID),
		"target", rec.TargetPath,
		"endorser", caller.String(),
	)
}

// DisputeAudit records a peer security challenge against an existing audit attestation.
func DisputeAudit(cur realm, auditID int, reason string) {
	if !cur.IsCurrent() {
		panic("verirealm: invalid realm execution context")
	}
	cleanReason := strings.TrimSpace(reason)
	if len(cleanReason) < 6 || len(cleanReason) > 300 {
		panic("verirealm: dispute reason must be 6..300 chars")
	}
	raw := auditsByID.Get(padID(auditID))
	if raw == nil {
		panic("verirealm: audit not found")
	}
	rec := raw.(*AuditRecord)
	caller := cur.Previous().Address()

	voteKey := ufmt.Sprintf("%d:%s", auditID, caller.String())
	if voteLedger.Has(voteKey) {
		panic("verirealm: caller already voted on this audit")
	}

	voteLedger.Set(voteKey, "dispute")
	rec.Disputes++
	rec.LastDispute = cleanReason

	prof := getOrCreateAuditor(rec.Auditor)
	prof.DisputesReceived++

	chain.Emit(
		"AuditDisputed",
		"audit_id", strconv.Itoa(auditID),
		"target", rec.TargetPath,
		"challenger", caller.String(),
		"reason", cleanReason,
	)
}

// FundBounty locks real ugnot into an on-chain bug-bounty escrow pool for targetPath.
// Enforces v1.0.0-rc.0 OriginSend safety: AssertOriginCall() + cur.Previous().IsUserCall().
func FundBounty(cur realm, targetPath string) int64 {
	if !cur.IsCurrent() {
		panic("verirealm: invalid realm execution context")
	}
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("verirealm: FundBounty requires a direct user EOA call")
	}

	cleanPath := risk.NormalizeRealmPath(targetPath)
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("verirealm: attach positive ugnot coins to fund a bounty")
	}

	sponsor := cur.Previous().Address()
	var pool *BountyPool
	if raw := bountiesByRealm.Get(cleanPath); raw != nil {
		pool = raw.(*BountyPool)
		if pool.Sponsor != sponsor {
			panic("verirealm: only existing bounty sponsor can top up this pool")
		}
		pool.EscrowUGNOT += sent
	} else {
		pool = &BountyPool{
			TargetPath:  cleanPath,
			Sponsor:     sponsor,
			EscrowUGNOT: sent,
		}
		bountiesByRealm.Set(cleanPath, pool)
	}

	totalEscrowUGNOT += sent

	chain.Emit(
		"BountyFunded",
		"target", cleanPath,
		"sponsor", sponsor.String(),
		"added_ugnot", strconv.FormatInt(sent, 10),
		"escrow_ugnot", strconv.FormatInt(pool.EscrowUGNOT, 10),
	)

	return pool.EscrowUGNOT
}

// ReleaseBounty pays an approved security researcher directly from the realm's ugnot escrow.
// Mints an ephemeral BankerTypeRealmSend inside function scope (never persisted) following CEI.
func ReleaseBounty(cur realm, targetPath string, recipient address, amountUGNOT int64, findingRef string) {
	if !cur.IsCurrent() {
		panic("verirealm: invalid realm execution context")
	}
	cleanPath := risk.NormalizeRealmPath(targetPath)
	if !recipient.IsValid() {
		panic("verirealm: invalid recipient address")
	}
	if amountUGNOT <= 0 {
		panic("verirealm: payout amount must be positive")
	}

	raw := bountiesByRealm.Get(cleanPath)
	if raw == nil {
		panic("verirealm: no bounty pool for target realm")
	}
	pool := raw.(*BountyPool)
	if cur.Previous().Address() != pool.Sponsor {
		panic("verirealm: only bounty sponsor may release funds")
	}
	if amountUGNOT > pool.EscrowUGNOT {
		panic("verirealm: insufficient escrowed ugnot")
	}

	// Checks-Effects-Interactions: mutate escrow accounting before external coin transfer
	pool.EscrowUGNOT -= amountUGNOT
	pool.PaidUGNOT += amountUGNOT
	pool.PayoutCount++
	pool.LastPayoutRef = strings.TrimSpace(findingRef)
	totalEscrowUGNOT -= amountUGNOT
	totalPaidUGNOT += amountUGNOT

	prof := getOrCreateAuditor(recipient)
	prof.EarnedUGNOT += amountUGNOT

	// Ephemeral RealmSend banker scoped strictly to this call (never stored in state)
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), recipient, chain.NewCoins(chain.NewCoin("ugnot", amountUGNOT)))

	chain.Emit(
		"BountyReleased",
		"target", cleanPath,
		"recipient", recipient.String(),
		"amount_ugnot", strconv.FormatInt(amountUGNOT, 10),
		"finding_ref", pool.LastPayoutRef,
	)
}

// -----------------------------------------------------------------------------
// Composable Cross-Realm Read API (Importable by other Gno DeFi / DAO realms)
// -----------------------------------------------------------------------------

// IsTrusted returns true iff targetPath has a recorded audit with zero Critical findings,
// zero unresolved majority disputes, and score >= minScore.
func IsTrusted(targetPath string, minScore int) bool {
	cleanPath := risk.NormalizeRealmPath(targetPath)
	raw := latestByRealm.Get(cleanPath)
	if raw == nil {
		return false
	}
	rec := raw.(*AuditRecord)
	if rec.Critical > 0 {
		return false
	}
	if rec.Disputes > rec.Endorsements && rec.Disputes > 0 {
		return false
	}
	return rec.Score >= minScore
}

// LatestScore exposes the latest on-chain security score and grade for any audited realm.
func LatestScore(targetPath string) (score int, grade string, critical int, found bool) {
	cleanPath := risk.NormalizeRealmPath(targetPath)
	raw := latestByRealm.Get(cleanPath)
	if raw == nil {
		return 0, "N/A", 0, false
	}
	rec := raw.(*AuditRecord)
	return rec.Score, rec.Grade, rec.Critical, true
}

// BountyBalance returns the currently escrowed ugnot balance for targetPath.
func BountyBalance(targetPath string) int64 {
	cleanPath := risk.NormalizeRealmPath(targetPath)
	raw := bountiesByRealm.Get(cleanPath)
	if raw == nil {
		return 0
	}
	return raw.(*BountyPool).EscrowUGNOT
}

// Stats returns top-level protocol telemetry counters.
func Stats() (totalAudits int, uniqueRealms int, activeBounties int, escrowUGNOT int64) {
	return nextAuditID, latestByRealm.Size(), bountiesByRealm.Size(), totalEscrowUGNOT
}
