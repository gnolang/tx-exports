// Package realmpulse implements an on-chain Interrealm-v2 security audit
// registry, staked community attestation ledger, and composable security gate
// for Gno.land realms.
package realmpulse

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	rp "gno.land/p/g14h2gg3epk9g5n3xyl0xehnky0tpcv53avgphfp/realmpulse/v0"
)

const (
	MinAttestStakeUgnot int64 = 100000 // 0.1 GNOT optional conviction stake
	MaxSourceBytes            = 64 * 1024
	MaxSummaryBytes           = 280
	MaxNoteBytes              = 280
	MaxTargetPathBytes        = 160
)

// AuditRecord stores an immutable on-chain deterministic security audit.
type AuditRecord struct {
	ID            uint64
	TargetPath    string
	Auditor       address
	BlockHeight   int64
	Summary       string
	Report        rp.Report
	VerifyCount   int
	DisputeCount  int
	TotalStakedUg int64
}

// Attestation records a community reviewer counter-signature or dispute on an audit.
type Attestation struct {
	Reviewer    address
	Verdict     string // "VERIFY" or "DISPUTE"
	Note        string
	StakeUgnot  int64
	BlockHeight int64
}

var (
	nextAuditID         seqid.ID
	auditsByID          = avl.NewTree() // seqid binary -> *AuditRecord
	latestByTarget      = avl.NewTree() // targetPath -> uint64 auditID
	attestationsByAudit = avl.NewTree() // seqid binary -> []*Attestation
	reviewerStakes      = avl.NewTree() // address.String() -> int64 ugnot
	totalAttestations   int
	passingLatestCount  int
)

func validateTargetPath(targetPath string) string {
	t := strings.TrimSpace(targetPath)
	if len(t) == 0 || len(t) > MaxTargetPathBytes {
		panic("targetPath must be 1..160 characters")
	}
	if !strings.HasPrefix(t, "gno.land/r/") && !strings.HasPrefix(t, "gno.land/p/") {
		panic("targetPath must start with gno.land/r/ or gno.land/p/")
	}
	if strings.ContainsAny(t, " \t\r\n") {
		panic("targetPath must not contain whitespace")
	}
	return t
}

func auditKey(id uint64) string {
	return seqid.ID(id).Binary()
}

// SubmitAudit runs the deterministic RealmPulse Interrealm-v2 static analyzer
// on-chain over sourceCode, persists an immutable AuditRecord, and emits an event.
func SubmitAudit(cur realm, targetPath string, sourceCode string, summary string) uint64 {
	target := validateTargetPath(targetPath)
	if len(sourceCode) == 0 || len(sourceCode) > MaxSourceBytes {
		panic("sourceCode must be 1..65536 bytes")
	}
	sum := strings.TrimSpace(summary)
	if len(sum) > MaxSummaryBytes {
		panic("summary exceeds 280 bytes")
	}

	auditor := cur.Previous().Address()
	rep := rp.AnalyzeSource(sourceCode)

	id := uint64(nextAuditID.Next())
	rec := &AuditRecord{
		ID:          id,
		TargetPath:  target,
		Auditor:     auditor,
		BlockHeight: runtime.ChainHeight(),
		Summary:     sum,
		Report:      rep,
	}

	// Update passingLatestCount cleanly when superseding a previous audit for targetPath.
	if prevIDVal := latestByTarget.Get(target); prevIDVal != nil {
		prevID := prevIDVal.(uint64)
		if prevRecVal := auditsByID.Get(auditKey(prevID)); prevRecVal != nil {
			prevRec := prevRecVal.(*AuditRecord)
			if prevRec.Report.Score >= 85 {
				passingLatestCount--
			}
		}
	}
	if rep.Score >= 85 {
		passingLatestCount++
	}

	key := auditKey(id)
	auditsByID.Set(key, rec)
	latestByTarget.Set(target, id)

	chain.Emit(
		"AuditSubmitted",
		"audit_id", strconv.FormatUint(id, 10),
		"target", target,
		"auditor", auditor.String(),
		"score", strconv.Itoa(rep.Score),
		"grade", rep.Grade,
		"sha256", rep.SourceSHA256,
	)

	return id
}

// AttestAudit lets any reviewer counter-sign ("VERIFY") or challenge ("DISPUTE")
// an existing audit, optionally attaching a withdrawable ugnot conviction stake.
// Strictly enforces cur.Previous().IsUserCall() whenever coins are sent.
func AttestAudit(cur realm, auditID uint64, verdict string, note string) {
	v := strings.ToUpper(strings.TrimSpace(verdict))
	if v != "VERIFY" && v != "DISPUTE" {
		panic("verdict must be VERIFY or DISPUTE")
	}
	cleanNote := strings.TrimSpace(note)
	if len(cleanNote) > MaxNoteBytes {
		panic("note exceeds 280 bytes")
	}

	key := auditKey(auditID)
	raw := auditsByID.Get(key)
	if raw == nil {
		panic("audit not found")
	}
	rec := raw.(*AuditRecord)

	reviewer := cur.Previous().Address()

	// Canonical Interrealm-v2 Payment Guard:
	// Inspect inbound OriginSend; if coins are sent, caller MUST be a direct EOA MsgCall.
	sent := unsafe.OriginSend()
	var stake int64
	if len(sent) > 0 {
		if !cur.Previous().IsUserCall() {
			panic("staked attestations require direct EOA MsgCall")
		}
		if len(sent) != 1 || sent[0].Denom != "ugnot" {
			panic("only ugnot stake is accepted")
		}
		stake = sent[0].Amount
		if stake < MinAttestStakeUgnot {
			panic("minimum conviction stake is 100000ugnot (0.1 GNOT)")
		}
		prevStake := int64(0)
		if existing := reviewerStakes.Get(reviewer.String()); existing != nil {
			prevStake = existing.(int64)
		}
		reviewerStakes.Set(reviewer.String(), prevStake+stake)
	}

	att := &Attestation{
		Reviewer:    reviewer,
		Verdict:     v,
		Note:        cleanNote,
		StakeUgnot:  stake,
		BlockHeight: runtime.ChainHeight(),
	}

	var list []*Attestation
	if existing := attestationsByAudit.Get(key); existing != nil {
		list = existing.([]*Attestation)
	}
	list = append(list, att)
	attestationsByAudit.Set(key, list)

	if v == "VERIFY" {
		rec.VerifyCount++
	} else {
		rec.DisputeCount++
	}
	rec.TotalStakedUg += stake
	totalAttestations++

	chain.Emit(
		"AuditAttested",
		"audit_id", strconv.FormatUint(auditID, 10),
		"target", rec.TargetPath,
		"reviewer", reviewer.String(),
		"verdict", v,
		"stake_ugnot", strconv.FormatInt(stake, 10),
	)
}

// WithdrawStake returns all conviction ugnot staked by the calling EOA.
// Prevents permanently locked coins in the realm treasury.
func WithdrawStake(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("WithdrawStake requires direct EOA MsgCall")
	}
	caller := cur.Previous().Address()
	raw := reviewerStakes.Get(caller.String())
	if raw == nil {
		panic("no staked balance to withdraw")
	}
	amount := raw.(int64)
	if amount <= 0 {
		panic("no staked balance to withdraw")
	}

	// Checks-Effects-Interactions: clear balance before outbound SendCoins.
	reviewerStakes.Set(caller.String(), int64(0))

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: amount}})

	chain.Emit(
		"StakeWithdrawn",
		"reviewer", caller.String(),
		"amount_ugnot", strconv.FormatInt(amount, 10),
	)
	return amount
}

// GetLatestScore is a composable read API allowing other realms or off-chain
// callers to query the latest deterministic security score and grade for targetPath.
func GetLatestScore(targetPath string) (score int, grade string, found bool) {
	idVal := latestByTarget.Get(strings.TrimSpace(targetPath))
	if idVal == nil {
		return 0, "", false
	}
	raw := auditsByID.Get(auditKey(idVal.(uint64)))
	if raw == nil {
		return 0, "", false
	}
	rec := raw.(*AuditRecord)
	return rec.Report.Score, rec.Report.Grade, true
}

// IsAuditPassing is a composable on-chain security gate for DAOs, treasuries,
// and AI agents: returns true iff targetPath has an audit with score >= minScore
// and zero critical findings.
func IsAuditPassing(targetPath string, minScore int) bool {
	idVal := latestByTarget.Get(strings.TrimSpace(targetPath))
	if idVal == nil {
		return false
	}
	raw := auditsByID.Get(auditKey(idVal.(uint64)))
	if raw == nil {
		return false
	}
	rec := raw.(*AuditRecord)
	return rec.Report.Score >= minScore && rec.Report.CriticalCount == 0
}

// GetAuditHash returns the SHA-256 hex fingerprint recorded for auditID.
func GetAuditHash(auditID uint64) string {
	raw := auditsByID.Get(auditKey(auditID))
	if raw == nil {
		return ""
	}
	return raw.(*AuditRecord).Report.SourceSHA256
}

// TotalAudits returns the total number of immutable audits stored in the registry.
func TotalAudits() int {
	return auditsByID.Size()
}

// ReviewerStake returns the withdrawable ugnot stake held for addr.
func ReviewerStake(addr address) int64 {
	raw := reviewerStakes.Get(addr.String())
	if raw == nil {
		return 0
	}
	return raw.(int64)
}
