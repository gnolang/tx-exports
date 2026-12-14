package registry

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

var (
	auditsByID  = avl.NewTree() // padUint64Key(id) -> *AuditRecord
	latestByPkg = avl.NewTree() // targetPkg -> uint64 (latest audit ID)
	pkgHistory  = avl.NewTree() // targetPkg -> []uint64
	voteTracker = avl.NewTree() // "<id>:<addr>" -> string ("endorse" | "dispute")
	nextAuditID uint64
	sumScores   int
	sumBlasts   int
	sumEndorses int
	sumDisputes int
)

// SubmitAudit records a new verifiable security & blast-radius attestation on-chain.
func SubmitAudit(
	cur realm,
	targetPkg string,
	sourceHash string,
	score int,
	highCount int,
	mediumCount int,
	depCount int,
	blastScore int,
	summary string,
) uint64 {
	if !cur.IsCurrent() {
		panic("realmscope: invalid realm context")
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("realmscope: invalid caller address")
	}

	if errMsg := validateTargetPkg(targetPkg); errMsg != "" {
		panic("realmscope: " + errMsg)
	}
	if errMsg := validateSourceHash(sourceHash); errMsg != "" {
		panic("realmscope: " + errMsg)
	}
	if score < 0 || score > 100 {
		panic("realmscope: score must be between 0 and 100")
	}
	if highCount < 0 || mediumCount < 0 || depCount < 0 {
		panic("realmscope: counts must be non-negative")
	}
	if blastScore < 0 || blastScore > 100 {
		panic("realmscope: blastScore must be between 0 and 100")
	}

	cleanPkg := strings.TrimSpace(targetPkg)
	cleanHash := strings.ToLower(strings.TrimSpace(sourceHash))
	cleanSummary := strings.TrimSpace(summary)
	if len(cleanSummary) > MaxSummaryLen {
		panic("realmscope: summary exceeds maximum length")
	}
	if cleanSummary == "" {
		cleanSummary = "Automated static & blast-radius audit via RealmScope"
	}

	nextAuditID++
	id := nextAuditID
	grade := ComputeGrade(score, highCount)
	blastTier := ComputeBlastTier(blastScore)

	rec := &AuditRecord{
		ID:          id,
		TargetPkg:   cleanPkg,
		SourceHash:  cleanHash,
		Score:       score,
		Grade:       grade,
		HighCount:   highCount,
		MediumCount: mediumCount,
		DepCount:    depCount,
		BlastScore:  blastScore,
		BlastTier:   blastTier,
		Summary:     cleanSummary,
		Auditor:     caller,
		BlockHeight: runtime.ChainHeight(),
	}

	auditsByID.Set(padUint64Key(id), rec)
	latestByPkg.Set(cleanPkg, id)

	var history []uint64
	if raw := pkgHistory.Get(cleanPkg); raw != nil {
		if existing, valid := raw.([]uint64); valid {
			history = existing
		}
	}
	history = append(history, id)
	pkgHistory.Set(cleanPkg, history)

	sumScores += score
	sumBlasts += blastScore

	chain.Emit(
		EventAuditSubmitted,
		"id", strconv.FormatUint(id, 10),
		"targetPkg", cleanPkg,
		"sourceHash", cleanHash,
		"grade", grade,
		"score", strconv.Itoa(score),
		"blastTier", blastTier,
		"auditor", caller.String(),
	)

	return id
}

// EndorseAudit allows a peer reviewer (other than the original auditor) to endorse an audit once.
func EndorseAudit(cur realm, auditID uint64) int {
	if !cur.IsCurrent() {
		panic("realmscope: invalid realm context")
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("realmscope: invalid caller address")
	}

	rec := getAuditRecordPtr(auditID)
	if rec == nil {
		panic("realmscope: audit not found")
	}
	if rec.Auditor == caller {
		panic("realmscope: auditor cannot endorse own audit")
	}

	voteKey := strconv.FormatUint(auditID, 10) + ":" + caller.String()
	if voteTracker.Has(voteKey) {
		panic("realmscope: caller already reviewed this audit")
	}

	voteTracker.Set(voteKey, "endorse")
	rec.Endorsements++
	sumEndorses++

	chain.Emit(
		EventAuditEndorsed,
		"id", strconv.FormatUint(auditID, 10),
		"reviewer", caller.String(),
	)
	return rec.Endorsements
}

// DisputeAudit allows any reviewer to flag a disputed audit once with a reason.
func DisputeAudit(cur realm, auditID uint64, reason string) int {
	if !cur.IsCurrent() {
		panic("realmscope: invalid realm context")
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("realmscope: invalid caller address")
	}

	rec := getAuditRecordPtr(auditID)
	if rec == nil {
		panic("realmscope: audit not found")
	}

	cleanReason := strings.TrimSpace(reason)
	if cleanReason == "" {
		panic("realmscope: dispute reason required")
	}
	if len(cleanReason) > MaxSummaryLen {
		panic("realmscope: dispute reason too long")
	}

	voteKey := strconv.FormatUint(auditID, 10) + ":" + caller.String()
	if voteTracker.Has(voteKey) {
		panic("realmscope: caller already reviewed this audit")
	}

	voteTracker.Set(voteKey, "dispute")
	rec.Disputes++
	sumDisputes++

	chain.Emit(
		EventAuditDisputed,
		"id", strconv.FormatUint(auditID, 10),
		"reviewer", caller.String(),
		"reason", cleanReason,
	)
	return rec.Disputes
}

func getAuditRecordPtr(id uint64) *AuditRecord {
	raw := auditsByID.Get(padUint64Key(id))
	if raw == nil {
		return nil
	}
	rec, valid := raw.(*AuditRecord)
	if !valid {
		return nil
	}
	return rec
}

// GetAudit returns a safe value copy of an audit record by ID.
func GetAudit(id uint64) (AuditRecord, bool) {
	rec := getAuditRecordPtr(id)
	if rec == nil {
		return AuditRecord{}, false
	}
	return *rec, true
}

// GetLatestAuditForPkg returns the most recent audit record for a given realm/package path.
func GetLatestAuditForPkg(targetPkg string) (AuditRecord, bool) {
	raw := latestByPkg.Get(strings.TrimSpace(targetPkg))
	if raw == nil {
		return AuditRecord{}, false
	}
	id, valid := raw.(uint64)
	if !valid {
		return AuditRecord{}, false
	}
	return GetAudit(id)
}

// GetAuditHistoryForPkg returns paginated audit records for a specific package (newest first).
func GetAuditHistoryForPkg(targetPkg string, limit int) []AuditRecord {
	if limit <= 0 || limit > MaxPageSize {
		limit = 20
	}
	raw := pkgHistory.Get(strings.TrimSpace(targetPkg))
	if raw == nil {
		return nil
	}
	ids, valid := raw.([]uint64)
	if !valid || len(ids) == 0 {
		return nil
	}

	out := make([]AuditRecord, 0, limit)
	for i := len(ids) - 1; i >= 0 && len(out) < limit; i-- {
		if rec, found := GetAudit(ids[i]); found {
			out = append(out, rec)
		}
	}
	return out
}

// ListAudits returns paginated audits in reverse chronological order (newest first).
func ListAudits(offset int, limit int) []AuditRecord {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > MaxPageSize {
		limit = 20
	}

	results := make([]AuditRecord, 0, limit)
	skipped := 0
	auditsByID.ReverseIterate("", "", func(_ string, value any) bool {
		if skipped < offset {
			skipped++
			return false
		}
		if rec, ok := value.(*AuditRecord); ok {
			results = append(results, *rec)
		}
		return len(results) >= limit
	})
	return results
}

// GetStats returns aggregate registry statistics.
func GetStats() RegistryStats {
	total := auditsByID.Size()
	avgScore := 0
	avgBlast := 0
	if total > 0 {
		avgScore = sumScores / total
		avgBlast = sumBlasts / total
	}
	return RegistryStats{
		TotalAudits:       total,
		UniqueRealms:      latestByPkg.Size(),
		TotalEndorsements: sumEndorses,
		TotalDisputes:     sumDisputes,
		AverageScore:      avgScore,
		AverageBlastScore: avgBlast,
	}
}
