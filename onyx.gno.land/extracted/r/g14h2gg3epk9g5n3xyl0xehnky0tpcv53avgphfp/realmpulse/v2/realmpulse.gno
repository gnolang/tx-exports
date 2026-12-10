// Package realmpulse implements a content-addressed, anti-spoofing on-chain
// Interrealm-v2 security audit registry, staked community consensus verifier,
// and composable security gate for Gno.land realms.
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
	rp "gno.land/p/g14h2gg3epk9g5n3xyl0xehnky0tpcv53avgphfp/realmpulse/v2"
)

const (
	MinAttestStakeUgnot    int64 = 100000 // 0.1 GNOT minimum staked review
	MinCanonicalStakeUgnot int64 = 200000 // 0.2 GNOT net verify stake required for canonical status
	MaxSourceBytes               = 64 * 1024
	MaxSummaryBytes              = 280
	MaxNoteBytes                 = 280
	MaxTargetPathBytes           = 160
)

// AuditRecord stores an immutable, content-addressed deterministic audit.
type AuditRecord struct {
	ID                   uint64
	TargetPath           string
	Auditor              address
	BlockHeight          int64
	Summary              string
	Report               rp.Report
	VerifyCount          int
	DisputeCount         int
	ActiveVerifyStakeUg  int64
	ActiveDisputeStakeUg int64
	Canonical            bool
}

// Attestation records a single unique reviewer's active or withdrawn verdict on an audit.
type Attestation struct {
	AuditID     uint64
	Reviewer    address
	Verdict     string // "VERIFY" or "DISPUTE"
	Note        string
	StakeUgnot  int64
	Active      bool
	BlockHeight int64
}

var (
	nextAuditID         seqid.ID
	auditsByID          = avl.NewTree() // seqid binary -> *AuditRecord
	auditsByHash        = avl.NewTree() // sha256 hex -> uint64 auditID (content-addressed, unforgeable)
	canonicalByTarget   = avl.NewTree() // targetPath -> uint64 auditID (staked consensus only)
	attestationsByAudit = avl.NewTree() // seqid binary -> *avl.Tree (reviewer.String() -> *Attestation)
	reviewerAuditIDs    = avl.NewTree() // reviewer.String() -> []uint64
	reviewerStakes      = avl.NewTree() // reviewer.String() -> int64 active withdrawable ugnot
	activeAttestCount   int
)

func isSafePathChar(c byte) bool {
	return (c >= 'a' && c <= 'z') ||
		(c >= 'A' && c <= 'Z') ||
		(c >= '0' && c <= '9') ||
		c == '/' || c == '_' || c == '.' || c == '-'
}

func validateTargetPath(targetPath string) string {
	t := strings.TrimSpace(targetPath)
	if len(t) == 0 || len(t) > MaxTargetPathBytes {
		panic("targetPath must be 1..160 characters")
	}
	if !strings.HasPrefix(t, "gno.land/r/") && !strings.HasPrefix(t, "gno.land/p/") {
		panic("targetPath must start with gno.land/r/ or gno.land/p/")
	}
	for i := 0; i < len(t); i++ {
		if !isSafePathChar(t[i]) {
			panic("targetPath contains invalid character; allowed: [a-zA-Z0-9/_.-]")
		}
	}
	return t
}

func auditKey(id uint64) string {
	return seqid.ID(id).Binary()
}

func getAudit(id uint64) (*AuditRecord, bool) {
	raw := auditsByID.Get(auditKey(id))
	if raw == nil {
		return nil, false
	}
	rec, ok := raw.(*AuditRecord)
	return rec, ok
}

func getAuditAttestTree(id uint64) *avl.Tree {
	key := auditKey(id)
	raw := attestationsByAudit.Get(key)
	if raw != nil {
		if tree, ok := raw.(*avl.Tree); ok {
			return tree
		}
	}
	tree := avl.NewTree()
	attestationsByAudit.Set(key, tree)
	return tree
}

func meetsCanonicalConsensus(rec *AuditRecord) bool {
	return rec.ActiveVerifyStakeUg >= MinCanonicalStakeUgnot &&
		rec.ActiveVerifyStakeUg > 2*rec.ActiveDisputeStakeUg
}

func recomputeCanonicalForTarget(targetPath string, candidate *AuditRecord) {
	if meetsCanonicalConsensus(candidate) {
		// Promote if no canonical exists yet, or if candidate has strictly higher active verify stake (or equal stake & newer ID).
		curCanonicalVal := canonicalByTarget.Get(targetPath)
		if curCanonicalVal == nil {
			candidate.Canonical = true
			canonicalByTarget.Set(targetPath, candidate.ID)
			return
		}
		curID, ok := curCanonicalVal.(uint64)
		if !ok || curID == candidate.ID {
			candidate.Canonical = true
			canonicalByTarget.Set(targetPath, candidate.ID)
			return
		}
		prevRec, prevOK := getAudit(curID)
		if !prevOK || !meetsCanonicalConsensus(prevRec) ||
			candidate.ActiveVerifyStakeUg > prevRec.ActiveVerifyStakeUg ||
			(candidate.ActiveVerifyStakeUg == prevRec.ActiveVerifyStakeUg && candidate.ID > prevRec.ID) {
			if prevOK {
				prevRec.Canonical = false
			}
			candidate.Canonical = true
			canonicalByTarget.Set(targetPath, candidate.ID)
		}
		return
	}

	// Candidate no longer meets threshold; demote if it was canonical.
	if candidate.Canonical {
		candidate.Canonical = false
		if curVal := canonicalByTarget.Get(targetPath); curVal != nil {
			if curID, ok := curVal.(uint64); ok && curID == candidate.ID {
				canonicalByTarget.Remove(targetPath)
			}
		}
	}
}

// SubmitAudit runs the deterministic RealmPulse v1 analyzer on-chain over sourceCode,
// seals an immutable content-addressed AuditRecord keyed by SHA-256, and emits an event.
// NOTE: SubmitAudit NEVER grants canonical status by itself — preventing unverified
// targetPath spoofing and overwrite DoS.
func SubmitAudit(cur realm, targetPath string, sourceCode string, summary string) uint64 {
	if len(unsafe.OriginSend()) > 0 {
		panic("SubmitAudit does not accept coins")
	}
	target := validateTargetPath(targetPath)
	trimmedSrc := strings.TrimSpace(sourceCode)
	if len(trimmedSrc) < 16 || len(sourceCode) > MaxSourceBytes {
		panic("sourceCode must be 16..65536 bytes of Gno source")
	}
	if !strings.Contains(sourceCode, "package ") {
		panic("sourceCode must contain a valid Gno package declaration")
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
		Canonical:   false,
	}

	auditsByID.Set(auditKey(id), rec)
	// Index content-addressed report by SHA-256 (deterministic report is identical for identical source).
	if !auditsByHash.Has(rep.SourceSHA256) {
		auditsByHash.Set(rep.SourceSHA256, id)
	}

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

// AttestAudit lets an independent EOA reviewer counter-sign ("VERIFY") or challenge
// ("DISPUTE") an audit with a withdrawable ugnot conviction stake.
// Enforces:
//   - Direct EOA MsgCall (cur.Previous().IsUserCall()) on ALL calls (blocks proxy Sybil loops)
//   - No self-attestation (reviewer != auditor)
//   - At most 1 active attestation per (auditID, reviewer)
//   - Minimum 100000ugnot (0.1 GNOT) conviction stake to prevent zero-cost spam
func AttestAudit(cur realm, auditID uint64, verdict string, note string) {
	if !cur.Previous().IsUserCall() {
		panic("AttestAudit requires direct EOA MsgCall")
	}
	v := strings.ToUpper(strings.TrimSpace(verdict))
	if v != "VERIFY" && v != "DISPUTE" {
		panic("verdict must be VERIFY or DISPUTE")
	}
	cleanNote := strings.TrimSpace(note)
	if len(cleanNote) > MaxNoteBytes {
		panic("note exceeds 280 bytes")
	}

	rec, ok := getAudit(auditID)
	if !ok {
		panic("audit not found")
	}

	reviewer := cur.Previous().Address()
	if reviewer == rec.Auditor {
		panic("auditor cannot self-attest own audit")
	}

	tree := getAuditAttestTree(auditID)
	if existingRaw := tree.Get(reviewer.String()); existingRaw != nil {
		if existing, ok := existingRaw.(*Attestation); ok && existing.Active {
			panic("reviewer already holds an active attestation on this audit")
		}
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" {
		panic("staked attestation requires single ugnot coin send")
	}
	stake := sent[0].Amount
	if stake < MinAttestStakeUgnot {
		panic("minimum conviction stake is 100000ugnot (0.1 GNOT)")
	}

	prevStake := int64(0)
	if sRaw := reviewerStakes.Get(reviewer.String()); sRaw != nil {
		if sVal, ok := sRaw.(int64); ok {
			prevStake = sVal
		}
	}
	reviewerStakes.Set(reviewer.String(), prevStake+stake)

	att := &Attestation{
		AuditID:     auditID,
		Reviewer:    reviewer,
		Verdict:     v,
		Note:        cleanNote,
		StakeUgnot:  stake,
		Active:      true,
		BlockHeight: runtime.ChainHeight(),
	}
	tree.Set(reviewer.String(), att)

	var rIDs []uint64
	if idsRaw := reviewerAuditIDs.Get(reviewer.String()); idsRaw != nil {
		if existingIDs, ok := idsRaw.([]uint64); ok {
			rIDs = existingIDs
		}
	}
	rIDs = append(rIDs, auditID)
	reviewerAuditIDs.Set(reviewer.String(), rIDs)

	if v == "VERIFY" {
		rec.VerifyCount++
		rec.ActiveVerifyStakeUg += stake
	} else {
		rec.DisputeCount++
		rec.ActiveDisputeStakeUg += stake
	}
	activeAttestCount++

	recomputeCanonicalForTarget(rec.TargetPath, rec)

	chain.Emit(
		"AuditAttested",
		"audit_id", strconv.FormatUint(auditID, 10),
		"target", rec.TargetPath,
		"reviewer", reviewer.String(),
		"verdict", v,
		"stake_ugnot", strconv.FormatInt(stake, 10),
		"canonical", strconv.FormatBool(rec.Canonical),
	)
}

// WithdrawStake refunds all active conviction ugnot staked by the calling EOA,
// marks their attestations WITHDRAWN, decrements active audit stake totals
// (eliminating phantom stake inflation), and recomputes canonical consensus.
func WithdrawStake(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("WithdrawStake requires direct EOA MsgCall")
	}
	if len(unsafe.OriginSend()) > 0 {
		panic("WithdrawStake does not accept coins")
	}

	caller := cur.Previous().Address()
	raw := reviewerStakes.Get(caller.String())
	if raw == nil {
		panic("no staked balance to withdraw")
	}
	amount, ok := raw.(int64)
	if !ok || amount <= 0 {
		panic("no staked balance to withdraw")
	}

	// Checks-Effects-Interactions: zero balance and deactivate attestations BEFORE SendCoins.
	reviewerStakes.Set(caller.String(), int64(0))

	if idsRaw := reviewerAuditIDs.Get(caller.String()); idsRaw != nil {
		if ids, ok := idsRaw.([]uint64); ok {
			for _, aid := range ids {
				rec, recOK := getAudit(aid)
				if !recOK {
					continue
				}
				tree := getAuditAttestTree(aid)
				if attRaw := tree.Get(caller.String()); attRaw != nil {
					if att, attOK := attRaw.(*Attestation); attOK && att.Active {
						att.Active = false
						if att.Verdict == "VERIFY" {
							if rec.VerifyCount > 0 {
								rec.VerifyCount--
							}
							rec.ActiveVerifyStakeUg -= att.StakeUgnot
							if rec.ActiveVerifyStakeUg < 0 {
								rec.ActiveVerifyStakeUg = 0
							}
						} else {
							if rec.DisputeCount > 0 {
								rec.DisputeCount--
							}
							rec.ActiveDisputeStakeUg -= att.StakeUgnot
							if rec.ActiveDisputeStakeUg < 0 {
								rec.ActiveDisputeStakeUg = 0
							}
						}
						if activeAttestCount > 0 {
							activeAttestCount--
						}
						recomputeCanonicalForTarget(rec.TargetPath, rec)
					}
				}
			}
		}
		reviewerAuditIDs.Remove(caller.String())
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: amount}})

	chain.Emit(
		"StakeWithdrawn",
		"reviewer", caller.String(),
		"amount_ugnot", strconv.FormatInt(amount, 10),
	)
	return amount
}

// IsHashPassing is the 100% unforgeable, content-addressed on-chain security gate:
// returns true iff the exact SHA-256 source hash has been deterministically audited
// on-chain with Score >= minScore and CriticalCount == 0.
func IsHashPassing(sourceSHA256 string, minScore int) bool {
	idRaw := auditsByHash.Get(strings.ToLower(strings.TrimSpace(sourceSHA256)))
	if idRaw == nil {
		return false
	}
	id, ok := idRaw.(uint64)
	if !ok {
		return false
	}
	rec, ok := getAudit(id)
	if !ok {
		return false
	}
	return rec.Report.Score >= minScore && rec.Report.CriticalCount == 0
}

// IsCanonicalAuditPassing is the staked-consensus target-path gate: returns true
// ONLY when targetPath has a CANONICAL audit backed by independent reviewer stake
// (>= MinCanonicalStakeUgnot and VerifyStake > 2*DisputeStake), Score >= minScore,
// and zero critical findings.
func IsCanonicalAuditPassing(targetPath string, minScore int) bool {
	idRaw := canonicalByTarget.Get(strings.TrimSpace(targetPath))
	if idRaw == nil {
		return false
	}
	id, ok := idRaw.(uint64)
	if !ok {
		return false
	}
	rec, ok := getAudit(id)
	if !ok || !rec.Canonical {
		return false
	}
	return rec.Report.Score >= minScore && rec.Report.CriticalCount == 0
}

// GetCanonicalScore returns the canonical staked-consensus score and grade for targetPath.
func GetCanonicalScore(targetPath string) (score int, grade string, found bool) {
	idRaw := canonicalByTarget.Get(strings.TrimSpace(targetPath))
	if idRaw == nil {
		return 0, "", false
	}
	id, ok := idRaw.(uint64)
	if !ok {
		return 0, "", false
	}
	rec, ok := getAudit(id)
	if !ok || !rec.Canonical {
		return 0, "", false
	}
	return rec.Report.Score, rec.Report.Grade, true
}

// GetAuditHash returns the SHA-256 hex digest recorded for auditID.
func GetAuditHash(auditID uint64) string {
	rec, ok := getAudit(auditID)
	if !ok {
		return ""
	}
	return rec.Report.SourceSHA256
}

// TotalAudits returns total submitted audits stored in the registry.
func TotalAudits() int {
	return auditsByID.Size()
}

// CanonicalCount returns the number of targets currently holding staked canonical audits.
func CanonicalCount() int {
	return canonicalByTarget.Size()
}

// ReviewerStake returns the active withdrawable ugnot stake held for addr.
func ReviewerStake(addr address) int64 {
	raw := reviewerStakes.Get(addr.String())
	if raw == nil {
		return 0
	}
	val, ok := raw.(int64)
	if !ok {
		return 0
	}
	return val
}
