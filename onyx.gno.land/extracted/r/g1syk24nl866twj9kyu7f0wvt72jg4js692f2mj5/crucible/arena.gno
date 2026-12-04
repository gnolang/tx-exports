package crucible

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

// Internal realm state — strictly unexported (Gno security guideline: zero leaked pointers).
// Note: no banker.Banker or realm value is ever stored in package state.
var (
	realms      []*RealmRecord
	realmIdx    map[string]int
	reports     []*FuzzReport
	challenges  []*Challenge
	submissions []*BreakSubmission
	breakers    []*BreakerStats
	breakerIdx  map[address]int

	escrowLockedUgnot int64
	nextReportID      int64
	nextChallengeID   int64
	nextSubID         int64
)

func init() {
	realmIdx = make(map[string]int)
	breakerIdx = make(map[address]int)
}

// RegisterRealm creates or updates a realm's verification passport.
// Only the initial registrant can update metadata for an already registered realm.
func RegisterRealm(cur realm, pkgPath, sourceHash, repoURL string) {
	pkgPath = strings.TrimSpace(pkgPath)
	sourceHash = strings.TrimSpace(sourceHash)
	repoURL = strings.TrimSpace(repoURL)

	if pkgPath == "" || !strings.HasPrefix(pkgPath, "gno.land/") {
		panic("arena: pkgPath must start with gno.land/")
	}
	if len(sourceHash) < 8 || len(sourceHash) > 128 {
		panic("arena: invalid sourceHash length")
	}

	caller := cur.Previous().Address()
	height := runtime.ChainHeight()

	if idx, ok := realmIdx[pkgPath]; ok {
		rec := realms[idx]
		if rec.Owner != caller {
			panic("arena: only realm owner can update registration")
		}
		if rec.SourceHash != sourceHash {
			// New source deployed; reset broken status until re-attested.
			rec.SourceHash = sourceHash
			rec.Status = StatusUnverified
			rec.TrustScore = 10
		}
		rec.RepoURL = repoURL
		rec.UpdatedHeight = height
		return
	}

	rec := &RealmRecord{
		PkgPath:       pkgPath,
		Owner:         caller,
		SourceHash:    sourceHash,
		RepoURL:       repoURL,
		Status:        StatusUnverified,
		TrustScore:    10,
		UpdatedHeight: height,
	}
	realmIdx[pkgPath] = len(realms)
	realms = append(realms, rec)
}

// ComputeCanonicalReportHash matches gno.land/p/crucible/fuzz.ComputeReportDigest
// and the off-chain Go CLI digest encoder byte-for-byte.
func ComputeCanonicalReportHash(
	pkgPath string,
	seed uint64,
	runs, propertiesCount, invariantsCount int,
	passed bool,
	shrunkTrace string,
) string {
	passStr := "0"
	if passed {
		passStr = "1"
	}
	payload := "crucible:v1|" +
		pkgPath + "|" +
		strconv.FormatUint(seed, 10) + "|" +
		strconv.Itoa(runs) + "|" +
		strconv.Itoa(propertiesCount) + "|" +
		strconv.Itoa(invariantsCount) + "|" +
		passStr + "|" +
		shrunkTrace
	sum := sha256.Sum256([]byte(payload))
	return hex.EncodeToString(sum[:])
}

// SubmitReport records a verifiable Proof-of-Fuzzing attestation on-chain.
// If reportHash is provided, it MUST match the canonical SHA-256 digest of the
// report parameters (preventing tampered/mismatched attestations).
func SubmitReport(
	cur realm,
	pkgPath string,
	sourceHash string,
	seed uint64,
	runs int,
	propertiesCount int,
	invariantsCount int,
	passed bool,
	shrunkTrace string,
	reportHash string,
) int64 {
	pkgPath = strings.TrimSpace(pkgPath)
	sourceHash = strings.TrimSpace(sourceHash)
	if pkgPath == "" || !strings.HasPrefix(pkgPath, "gno.land/") {
		panic("arena: pkgPath must start with gno.land/")
	}
	if runs <= 0 || runs > 10000000 {
		panic("arena: runs must be in (0, 10000000]")
	}
	if propertiesCount < 0 || invariantsCount < 0 || (propertiesCount+invariantsCount) == 0 {
		panic("arena: report must cover at least one property or invariant")
	}
	if !passed && strings.TrimSpace(shrunkTrace) == "" {
		panic("arena: failing report must include shrunkTrace counterexample")
	}

	expectedHash := ComputeCanonicalReportHash(pkgPath, seed, runs, propertiesCount, invariantsCount, passed, shrunkTrace)
	if reportHash != "" && reportHash != expectedHash {
		panic("arena: reportHash mismatch with canonical digest")
	}
	if reportHash == "" {
		reportHash = expectedHash
	}

	caller := cur.Previous().Address()
	height := runtime.ChainHeight()

	// Auto-register if unseen so any auditor can attest any live Gno realm.
	idx, ok := realmIdx[pkgPath]
	if !ok {
		rec := &RealmRecord{
			PkgPath:       pkgPath,
			Owner:         caller,
			SourceHash:    sourceHash,
			Status:        StatusUnverified,
			TrustScore:    10,
			UpdatedHeight: height,
		}
		idx = len(realms)
		realmIdx[pkgPath] = idx
		realms = append(realms, rec)
	}

	nextReportID++
	rep := &FuzzReport{
		ID:              nextReportID,
		PkgPath:         pkgPath,
		Submitter:       caller,
		SourceHash:      sourceHash,
		Seed:            seed,
		Runs:            runs,
		PropertiesCount: propertiesCount,
		InvariantsCount: invariantsCount,
		Passed:          passed,
		ShrunkTrace:     shrunkTrace,
		ReportHash:      reportHash,
		Height:          height,
	}
	reports = append(reports, rep)

	rec := realms[idx]
	rec.SourceHash = sourceHash
	rec.TotalRuns += runs
	if propertiesCount > rec.PropertiesCount {
		rec.PropertiesCount = propertiesCount
	}
	if invariantsCount > rec.InvariantsCount {
		rec.InvariantsCount = invariantsCount
	}
	rec.ReportCount++
	rec.LastSeed = seed
	rec.LastReportHash = reportHash
	rec.LastShrunkTrace = shrunkTrace
	rec.UpdatedHeight = height

	if passed {
		if rec.Status != StatusBroken {
			rec.Status = StatusVerified
		}
		rec.TrustScore = computeTrustScore(rec)
	} else {
		rec.Status = StatusBroken
		rec.TrustScore = 0
	}

	stats := getOrCreateBreaker(caller)
	stats.ReportsSent++

	return rep.ID
}

func computeTrustScore(rec *RealmRecord) int {
	if rec.Status == StatusBroken {
		return 0
	}
	score := 20
	if rec.TotalRuns >= 100 {
		score += 20
	}
	if rec.TotalRuns >= 1000 {
		score += 20
	}
	if rec.PropertiesCount >= 3 {
		score += 15
	}
	if rec.InvariantsCount >= 1 {
		score += 15
	}
	if rec.InvariantsCount >= 3 {
		score += 10
	}
	if score > 100 {
		score = 100
	}
	return score
}

// CreateChallenge opens an escrowed ugnot Invariant Bounty in the Crucible Arena.
// Strictly EOA-gated (cur.Previous().IsUserCall()) per Gno v1.8 payment-guard spec
// so intermediate realms or MsgRun scripts cannot spoof OriginSend().
func CreateChallenge(cur realm, targetPkgPath, invariantDesc, seedHint string) int64 {
	if !cur.Previous().IsUserCall() {
		panic("arena: CreateChallenge requires direct EOA MsgCall")
	}

	targetPkgPath = strings.TrimSpace(targetPkgPath)
	invariantDesc = strings.TrimSpace(invariantDesc)
	if targetPkgPath == "" || !strings.HasPrefix(targetPkgPath, "gno.land/") {
		panic("arena: targetPkgPath must start with gno.land/")
	}
	if len(invariantDesc) < 8 || len(invariantDesc) > 400 {
		panic("arena: invariantDesc must be 8..400 chars")
	}

	sent := unsafe.OriginSend()
	reward := sent.AmountOf("ugnot")
	if reward <= 0 {
		panic("arena: must attach positive ugnot bounty")
	}

	caller := cur.Previous().Address()
	height := runtime.ChainHeight()

	nextChallengeID++
	ch := &Challenge{
		ID:            nextChallengeID,
		TargetPkgPath: targetPkgPath,
		Creator:       caller,
		InvariantDesc: invariantDesc,
		SeedHint:      strings.TrimSpace(seedHint),
		RewardUgnot:   reward,
		Status:        ChallengeOpen,
		CreatedHeight: height,
	}
	challenges = append(challenges, ch)
	escrowLockedUgnot += reward

	return ch.ID
}

// SubmitBreak submits a reproducible minimal counterexample against an OPEN challenge.
func SubmitBreak(cur realm, challengeID int64, seed uint64, shrunkTrace, proofHash string) int64 {
	ch := findChallenge(challengeID)
	if ch == nil {
		panic("arena: challenge not found")
	}
	if ch.Status != ChallengeOpen {
		panic("arena: challenge is not open")
	}
	shrunkTrace = strings.TrimSpace(shrunkTrace)
	if len(shrunkTrace) < 3 || len(shrunkTrace) > 1000 {
		panic("arena: invalid shrunkTrace length")
	}

	caller := cur.Previous().Address()
	if caller == ch.Creator {
		panic("arena: challenge creator cannot submit break against own bounty")
	}

	if proofHash == "" {
		sum := sha256.Sum256([]byte("break:v1|" + strconv.FormatInt(challengeID, 10) + "|" + strconv.FormatUint(seed, 10) + "|" + shrunkTrace))
		proofHash = hex.EncodeToString(sum[:])
	}

	nextSubID++
	sub := &BreakSubmission{
		ID:          nextSubID,
		ChallengeID: challengeID,
		Breaker:     caller,
		Seed:        seed,
		ShrunkTrace: shrunkTrace,
		ProofHash:   proofHash,
		Verdict:     BreakPending,
		Height:      runtime.ChainHeight(),
	}
	submissions = append(submissions, sub)
	return sub.ID
}

// AcceptBreak settles an OPEN challenge in favor of a valid counterexample submission,
// updating all accounting BEFORE disbursing escrowed ugnot (Checks-Effects-Interactions).
func AcceptBreak(cur realm, challengeID, submissionID int64) {
	ch := findChallenge(challengeID)
	if ch == nil {
		panic("arena: challenge not found")
	}
	if ch.Status != ChallengeOpen {
		panic("arena: challenge already closed")
	}
	if cur.Previous().Address() != ch.Creator {
		panic("arena: only challenge creator can accept a break")
	}

	sub := findSubmission(submissionID)
	if sub == nil || sub.ChallengeID != challengeID {
		panic("arena: submission not found for challenge")
	}
	if sub.Verdict != BreakPending {
		panic("arena: submission already resolved")
	}

	// EFFECTS BEFORE INTERACTIONS
	payout := ch.RewardUgnot
	ch.Status = ChallengeSolved
	ch.Winner = sub.Breaker
	ch.WinningSubID = sub.ID
	ch.ClosedHeight = runtime.ChainHeight()
	sub.Verdict = BreakAccepted
	sub.Note = "verified counterexample"
	escrowLockedUgnot -= payout

	// Mark target realm as BROKEN if registered.
	if idx, ok := realmIdx[ch.TargetPkgPath]; ok {
		rec := realms[idx]
		rec.Status = StatusBroken
		rec.TrustScore = 0
		rec.LastSeed = sub.Seed
		rec.LastShrunkTrace = sub.ShrunkTrace
		rec.UpdatedHeight = ch.ClosedHeight
	}

	// Update breaker leaderboard.
	stats := getOrCreateBreaker(sub.Breaker)
	stats.BreaksWon++
	stats.EarnedUgnot += payout

	// INTERACTION: ephemeral banker minted locally and never persisted.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), sub.Breaker, chain.NewCoins(chain.NewCoin("ugnot", payout)))
}

// RejectBreak marks a pending break submission as invalid with an explanation.
func RejectBreak(cur realm, challengeID, submissionID int64, reason string) {
	ch := findChallenge(challengeID)
	if ch == nil {
		panic("arena: challenge not found")
	}
	if cur.Previous().Address() != ch.Creator {
		panic("arena: only challenge creator can reject a break")
	}
	sub := findSubmission(submissionID)
	if sub == nil || sub.ChallengeID != challengeID {
		panic("arena: submission not found for challenge")
	}
	if sub.Verdict != BreakPending {
		panic("arena: submission already resolved")
	}
	sub.Verdict = BreakRejected
	sub.Note = strings.TrimSpace(reason)
}

// CancelChallenge refunds an OPEN challenge with zero pending submissions back to its creator.
func CancelChallenge(cur realm, challengeID int64) {
	ch := findChallenge(challengeID)
	if ch == nil {
		panic("arena: challenge not found")
	}
	if ch.Status != ChallengeOpen {
		panic("arena: challenge is not open")
	}
	if cur.Previous().Address() != ch.Creator {
		panic("arena: only challenge creator can cancel")
	}
	for _, s := range submissions {
		if s.ChallengeID == challengeID && s.Verdict == BreakPending {
			panic("arena: resolve pending break submissions before cancelling")
		}
	}

	// EFFECTS BEFORE INTERACTIONS
	refund := ch.RewardUgnot
	ch.Status = ChallengeCancelled
	ch.ClosedHeight = runtime.ChainHeight()
	escrowLockedUgnot -= refund

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), ch.Creator, chain.NewCoins(chain.NewCoin("ugnot", refund)))
}

// --- Composable Cross-Realm Query API (by-value returns, zero leaked pointers) ---

// IsVerified returns true if pkgPath has a passing Proof-of-Fuzzing attestation
// and no unresolved invariant breaks.
func IsVerified(pkgPath string) bool {
	idx, ok := realmIdx[pkgPath]
	if !ok {
		return false
	}
	return realms[idx].Status == StatusVerified
}

// GetTrustScore returns the 0..100 Crucible Trust Score for pkgPath.
func GetTrustScore(pkgPath string) int {
	idx, ok := realmIdx[pkgPath]
	if !ok {
		return 0
	}
	return realms[idx].TrustScore
}

// GetRealmSummary returns a by-value copy of the RealmRecord for pkgPath.
func GetRealmSummary(pkgPath string) (RealmRecord, bool) {
	idx, ok := realmIdx[pkgPath]
	if !ok {
		return RealmRecord{}, false
	}
	return *realms[idx], true
}

// GetChallenge returns a by-value copy of a Challenge by ID.
func GetChallenge(id int64) (Challenge, bool) {
	ch := findChallenge(id)
	if ch == nil {
		return Challenge{}, false
	}
	return *ch, true
}

// EscrowTotal returns total ugnot currently locked across all OPEN challenges.
func EscrowTotal() int64 {
	return escrowLockedUgnot
}

// Counts returns (registeredRealms, totalReports, totalChallenges, openChallenges).
func Counts() (int, int, int, int) {
	open := 0
	for _, ch := range challenges {
		if ch.Status == ChallengeOpen {
			open++
		}
	}
	return len(realms), len(reports), len(challenges), open
}

func findChallenge(id int64) *Challenge {
	if id <= 0 || int(id) > len(challenges) {
		return nil
	}
	return challenges[id-1]
}

func findSubmission(id int64) *BreakSubmission {
	if id <= 0 || int(id) > len(submissions) {
		return nil
	}
	return submissions[id-1]
}

func getOrCreateBreaker(addr address) *BreakerStats {
	if idx, ok := breakerIdx[addr]; ok {
		return breakers[idx]
	}
	st := &BreakerStats{Address: addr}
	breakerIdx[addr] = len(breakers)
	breakers = append(breakers, st)
	return st
}
