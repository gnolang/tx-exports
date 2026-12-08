// Package veriledger implements a zero-trust, commit-reveal security audit
// and developer bounty escrow protocol on Gno.land.
package veriledger

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g19hmgm8zj0uyss4v5g98p2n9x8nu2epvldmqyp4/escrowmath"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	// DefaultFeeBps is the default 2.50% protocol fee on settled payouts.
	DefaultFeeBps int64 = 250
	// MaxProtocolFeeBps caps protocol fees at 10.00% to protect participants.
	MaxProtocolFeeBps int64 = 1000
	// MinBountyUgnot is the minimum 0.1 GNOT (100,000 ugnot) bounty escrow.
	MinBountyUgnot int64 = 100_000
	// ReviewGraceBlocks protects revealed findings from premature issuer refunds.
	ReviewGraceBlocks int64 = 100

	BountyOpen     = "open"
	BountyAwarded  = "awarded"
	BountyRefunded = "refunded"

	SubCommitted = "committed"
	SubRevealed  = "revealed"
	SubPaid      = "paid"
)

type Bounty struct {
	ID             uint64
	Issuer         address
	Title          string
	ScopeURI       string
	Severity       string
	EscrowUgnot    int64
	InitialUgnot   int64
	PaidUgnot      int64
	CreatedHeight  int64
	DeadlineHeight int64
	Status         string
	CommitCount    uint64
	RevealedCount  uint64
	SubmissionIDs  []uint64
}

type Submission struct {
	ID              uint64
	BountyID        uint64
	Researcher      address
	CommitHex       string
	ReportURI       string
	Status          string
	CommittedHeight int64
	RevealedHeight  int64
	AwardedUgnot    int64
}

type ResearcherStats struct {
	Address          address
	VerifiedFindings uint64
	TotalEarnedUgnot int64
	ReputationScore  uint64
}

var (
	admin          address
	protocolFeeBps int64 = DefaultFeeBps
	treasuryUgnot  int64
	totalEscrowed  int64
	totalPaidUgnot int64
	totalBounties  uint64
	totalVerified  uint64

	bountySeq     seqid.ID
	submissionSeq seqid.ID

	bountiesByID    *avl.Tree // seqid string -> *Bounty
	submissionsByID *avl.Tree // seqid string -> *Submission
	commitIndex     *avl.Tree // "<bountyID>|<researcher>" -> uint64 submissionID
	leaderboard     *avl.Tree // researcher addr string -> *ResearcherStats
)

func init(cur realm) {
	admin = cur.Previous().Address()
	initState()
}

func initState() {
	bountiesByID = avl.NewTree()
	submissionsByID = avl.NewTree()
	commitIndex = avl.NewTree()
	leaderboard = avl.NewTree()
}

// CreateBounty locks inbound ugnot in escrow and publishes a new audit/dev bounty.
func CreateBounty(cur realm, title string, scopeURI string, severity string, durationBlocks int64) uint64 {
	// Security invariant: require direct EOA call so unsafe.OriginSend() matches
	// funds actually deposited into this realm (blocks maketx run / wrapper bypass).
	if !cur.Previous().IsUserCall() {
		panic("veriledger: direct user call (maketx call) required for deposits")
	}
	ugnot := unsafe.OriginSend().AmountOf("ugnot")
	if ugnot < MinBountyUgnot {
		panic("veriledger: minimum bounty escrow is 100000 ugnot")
	}

	cleanTitle := strings.TrimSpace(title)
	if len(cleanTitle) < 3 || len(cleanTitle) > 120 {
		panic("veriledger: title must be 3..120 characters")
	}
	cleanScope := strings.TrimSpace(scopeURI)
	if len(cleanScope) < 3 || len(cleanScope) > 240 {
		panic("veriledger: scopeURI must be 3..240 characters")
	}
	if _, _, err := escrowmath.SeverityWeightBps(severity); err != nil {
		panic(err.Error())
	}
	if durationBlocks <= 0 {
		panic("veriledger: durationBlocks must be positive")
	}

	issuer := cur.Previous().Address()
	id := uint64(bountySeq.Next())
	now := runtime.ChainHeight()

	b := &Bounty{
		ID:             id,
		Issuer:         issuer,
		Title:          cleanTitle,
		ScopeURI:       cleanScope,
		Severity:       strings.ToLower(strings.TrimSpace(severity)),
		EscrowUgnot:    ugnot,
		InitialUgnot:   ugnot,
		CreatedHeight:  now,
		DeadlineHeight: now + durationBlocks,
		Status:         BountyOpen,
	}
	bountiesByID.Set(seqid.ID(id).String(), b)
	totalEscrowed += ugnot
	totalBounties++

	chain.Emit(
		"BountyCreated",
		"bounty_id", strconv.FormatUint(id, 10),
		"issuer", issuer.String(),
		"escrow_ugnot", strconv.FormatInt(ugnot, 10),
		"severity", b.Severity,
		"deadline_height", strconv.FormatInt(b.DeadlineHeight, 10),
	)
	return id
}

// TopUpBounty adds additional ugnot to an existing open bounty's escrow.
func TopUpBounty(cur realm, bountyID uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("veriledger: direct user call (maketx call) required for deposits")
	}
	ugnot := unsafe.OriginSend().AmountOf("ugnot")
	if ugnot <= 0 {
		panic("veriledger: top-up amount must be positive ugnot")
	}

	b := mustGetBounty(bountyID)
	if b.Status != BountyOpen {
		panic("veriledger: bounty is not open")
	}

	b.EscrowUgnot += ugnot
	b.InitialUgnot += ugnot
	totalEscrowed += ugnot

	chain.Emit(
		"BountyToppedUp",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"funder", cur.Previous().Address().String(),
		"added_ugnot", strconv.FormatInt(ugnot, 10),
		"escrow_ugnot", strconv.FormatInt(b.EscrowUgnot, 10),
	)
	return b.EscrowUgnot
}

// CommitFinding submits a domain-separated SHA-256 commitment hash prior to reveal.
// Preimage format: VERILEDGER_V1|<bountyID>|<researcher>|<salt>|<reportURI>
func CommitFinding(cur realm, bountyID uint64, commitHex string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("veriledger: direct user call required")
	}
	b := mustGetBounty(bountyID)
	if b.Status != BountyOpen {
		panic("veriledger: bounty is not open")
	}
	if runtime.ChainHeight() > b.DeadlineHeight {
		panic("veriledger: bounty deadline has passed")
	}

	researcher := cur.Previous().Address()
	if researcher == b.Issuer {
		panic("veriledger: bounty issuer cannot submit findings")
	}
	normalizedHex := strings.ToLower(strings.TrimSpace(commitHex))
	if !escrowmath.IsValidSHA256Hex(normalizedHex) {
		panic("veriledger: commitHex must be 64 lowercase hex characters")
	}

	idxKey := commitLookupKey(bountyID, researcher)
	if commitIndex.Has(idxKey) {
		panic("veriledger: researcher already committed to this bounty")
	}

	subID := uint64(submissionSeq.Next())
	sub := &Submission{
		ID:              subID,
		BountyID:        bountyID,
		Researcher:      researcher,
		CommitHex:       normalizedHex,
		Status:          SubCommitted,
		CommittedHeight: runtime.ChainHeight(),
	}
	submissionsByID.Set(seqid.ID(subID).String(), sub)
	commitIndex.Set(idxKey, subID)

	b.CommitCount++
	b.SubmissionIDs = append(b.SubmissionIDs, subID)

	chain.Emit(
		"FindingCommitted",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"submission_id", strconv.FormatUint(subID, 10),
		"researcher", researcher.String(),
		"commit_hex", normalizedHex,
	)
	return subID
}

// RevealFinding verifies the researcher's preimage against their prior commitment.
func RevealFinding(cur realm, bountyID uint64, submissionID uint64, salt string, reportURI string) {
	if !cur.Previous().IsUserCall() {
		panic("veriledger: direct user call required")
	}
	b := mustGetBounty(bountyID)
	if b.Status != BountyOpen {
		panic("veriledger: bounty is not open")
	}
	sub := mustGetSubmission(submissionID)
	if sub.BountyID != bountyID {
		panic("veriledger: submission does not belong to bounty")
	}
	caller := cur.Previous().Address()
	if caller != sub.Researcher {
		panic("veriledger: only original committer can reveal")
	}
	if sub.Status != SubCommitted {
		panic("veriledger: submission already revealed or settled")
	}

	cleanURI := strings.TrimSpace(reportURI)
	if len(cleanURI) < 3 || len(cleanURI) > 240 {
		panic("veriledger: reportURI must be 3..240 characters")
	}

	ok, err := escrowmath.VerifyCommitDigest(bountyID, caller, salt, cleanURI, sub.CommitHex)
	if err != nil {
		panic(err.Error())
	}
	if !ok {
		panic("veriledger: commit-reveal digest mismatch")
	}

	sub.ReportURI = cleanURI
	sub.Status = SubRevealed
	sub.RevealedHeight = runtime.ChainHeight()
	b.RevealedCount++

	chain.Emit(
		"FindingRevealed",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"submission_id", strconv.FormatUint(submissionID, 10),
		"researcher", caller.String(),
		"report_uri", cleanURI,
	)
}

// ApprovePayout settles awardBps (1..10000) of remaining bounty escrow to the researcher.
func ApprovePayout(cur realm, bountyID uint64, submissionID uint64, awardBps int64) (netUgnot int64, feeUgnot int64) {
	if !cur.Previous().IsUserCall() {
		panic("veriledger: direct user call required")
	}
	b := mustGetBounty(bountyID)
	if b.Status != BountyOpen {
		panic("veriledger: bounty is not open")
	}
	caller := cur.Previous().Address()
	if caller != b.Issuer {
		panic("veriledger: only bounty issuer can approve payout")
	}
	if awardBps <= 0 || awardBps > escrowmath.MaxBps {
		panic("veriledger: awardBps must be between 1 and 10000")
	}
	if b.EscrowUgnot <= 0 {
		panic("veriledger: bounty escrow exhausted")
	}

	sub := mustGetSubmission(submissionID)
	if sub.BountyID != bountyID {
		panic("veriledger: submission does not belong to bounty")
	}
	if sub.Status != SubRevealed {
		panic("veriledger: submission must be in revealed state")
	}
	if sub.Researcher == b.Issuer {
		panic("veriledger: issuer cannot self-claim")
	}

	// Calculate gross award out of remaining escrow using SplitBps.
	// SplitBps(escrow, awardBps) returns (remaining, grossAward).
	remaining, grossAward, err := escrowmath.SplitBps(b.EscrowUgnot, awardBps)
	if err != nil {
		panic(err.Error())
	}
	if grossAward <= 0 {
		panic("veriledger: computed gross award is zero")
	}

	netUgnot, feeUgnot, err = escrowmath.SplitBps(grossAward, protocolFeeBps)
	if err != nil {
		panic(err.Error())
	}

	// Effects before external coin transfer.
	b.EscrowUgnot = remaining
	b.PaidUgnot += grossAward
	if b.EscrowUgnot == 0 {
		b.Status = BountyAwarded
	}
	sub.Status = SubPaid
	sub.AwardedUgnot = netUgnot
	treasuryUgnot += feeUgnot
	totalEscrowed -= grossAward
	totalPaidUgnot += netUgnot
	totalVerified++

	updateResearcherStats(sub.Researcher, b.Severity, netUgnot)

	if netUgnot > 0 {
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		banker_.SendCoins(cur.Address(), sub.Researcher, chain.NewCoins(chain.NewCoin("ugnot", netUgnot)))
	}

	chain.Emit(
		"PayoutApproved",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"submission_id", strconv.FormatUint(submissionID, 10),
		"researcher", sub.Researcher.String(),
		"net_ugnot", strconv.FormatInt(netUgnot, 10),
		"fee_ugnot", strconv.FormatInt(feeUgnot, 10),
	)
	return netUgnot, feeUgnot
}

// CancelOrRefundExpired returns remaining escrow to the issuer after deadline.
// If findings were revealed, enforces ReviewGraceBlocks to prevent rug-pulls.
func CancelOrRefundExpired(cur realm, bountyID uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("veriledger: direct user call required")
	}
	b := mustGetBounty(bountyID)
	if b.Status != BountyOpen {
		panic("veriledger: bounty is not open")
	}
	caller := cur.Previous().Address()
	if caller != b.Issuer {
		panic("veriledger: only bounty issuer can refund")
	}

	now := runtime.ChainHeight()
	if now <= b.DeadlineHeight {
		panic("veriledger: bounty deadline has not passed")
	}
	if b.RevealedCount > 0 && now <= b.DeadlineHeight+ReviewGraceBlocks {
		panic("veriledger: review grace period active for revealed findings")
	}

	refund := b.EscrowUgnot
	b.EscrowUgnot = 0
	b.Status = BountyRefunded
	totalEscrowed -= refund

	if refund > 0 {
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		banker_.SendCoins(cur.Address(), b.Issuer, chain.NewCoins(chain.NewCoin("ugnot", refund)))
	}

	chain.Emit(
		"BountyRefunded",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"issuer", b.Issuer.String(),
		"refund_ugnot", strconv.FormatInt(refund, 10),
	)
	return refund
}

// SetProtocolFeeBps lets the realm admin adjust protocolFeeBps (capped at 10%).
func SetProtocolFeeBps(cur realm, newFeeBps int64) {
	if cur.Previous().Address() != admin {
		panic("veriledger: unauthorized admin call")
	}
	if newFeeBps < 0 || newFeeBps > MaxProtocolFeeBps {
		panic("veriledger: fee bps exceeds cap")
	}
	protocolFeeBps = newFeeBps
}

// WithdrawTreasuryFees lets the realm admin withdraw accrued protocol fees.
func WithdrawTreasuryFees(cur realm, recipient address) int64 {
	if cur.Previous().Address() != admin {
		panic("veriledger: unauthorized admin call")
	}
	if !recipient.IsValid() {
		panic("veriledger: invalid recipient address")
	}
	amt := treasuryUgnot
	if amt <= 0 {
		panic("veriledger: no treasury fees available")
	}
	treasuryUgnot = 0
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), recipient, chain.NewCoins(chain.NewCoin("ugnot", amt)))
	return amt
}

// --- Pure read-only queries (safe value copies, never expose mutable pointers) ---

func GetBountySnapshot(bountyID uint64) (Bounty, bool) {
	raw := bountiesByID.Get(seqid.ID(bountyID).String())
	if raw == nil {
		return Bounty{}, false
	}
	b := raw.(*Bounty)
	copyB := *b
	copyB.SubmissionIDs = append([]uint64(nil), b.SubmissionIDs...)
	return copyB, true
}

func GetSubmissionSnapshot(submissionID uint64) (Submission, bool) {
	raw := submissionsByID.Get(seqid.ID(submissionID).String())
	if raw == nil {
		return Submission{}, false
	}
	return *(raw.(*Submission)), true
}

func GetStatsJSON() string {
	return `{"total_bounties":` + strconv.FormatUint(totalBounties, 10) +
		`,"total_escrowed_ugnot":` + strconv.FormatInt(totalEscrowed, 10) +
		`,"total_paid_ugnot":` + strconv.FormatInt(totalPaidUgnot, 10) +
		`,"treasury_ugnot":` + strconv.FormatInt(treasuryUgnot, 10) +
		`,"total_verified_findings":` + strconv.FormatUint(totalVerified, 10) +
		`,"protocol_fee_bps":` + strconv.FormatInt(protocolFeeBps, 10) +
		`,"chain_height":` + strconv.FormatInt(runtime.ChainHeight(), 10) + `}`
}

func GetBountiesJSON() string {
	var sb strings.Builder
	sb.WriteByte('[')
	first := true
	bountiesByID.Iterate("", "", func(_ string, v any) bool {
		b := v.(*Bounty)
		if !first {
			sb.WriteByte(',')
		}
		first = false
		sb.WriteString(bountyToJSON(b))
		return false
	})
	sb.WriteByte(']')
	return sb.String()
}

func GetBountyJSON(bountyID uint64) string {
	raw := bountiesByID.Get(seqid.ID(bountyID).String())
	if raw == nil {
		return "{}"
	}
	return bountyToJSON(raw.(*Bounty))
}

func bountyToJSON(b *Bounty) string {
	return `{"id":` + strconv.FormatUint(b.ID, 10) +
		`,"issuer":"` + escapeJSON(b.Issuer.String()) + `"` +
		`,"title":"` + escapeJSON(b.Title) + `"` +
		`,"scope_uri":"` + escapeJSON(b.ScopeURI) + `"` +
		`,"severity":"` + escapeJSON(b.Severity) + `"` +
		`,"escrow_ugnot":` + strconv.FormatInt(b.EscrowUgnot, 10) +
		`,"initial_ugnot":` + strconv.FormatInt(b.InitialUgnot, 10) +
		`,"paid_ugnot":` + strconv.FormatInt(b.PaidUgnot, 10) +
		`,"created_height":` + strconv.FormatInt(b.CreatedHeight, 10) +
		`,"deadline_height":` + strconv.FormatInt(b.DeadlineHeight, 10) +
		`,"status":"` + escapeJSON(b.Status) + `"` +
		`,"commit_count":` + strconv.FormatUint(b.CommitCount, 10) +
		`,"revealed_count":` + strconv.FormatUint(b.RevealedCount, 10) + `}`
}

func escapeJSON(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	s = strings.ReplaceAll(s, "\r", `\r`)
	s = strings.ReplaceAll(s, "\t", `\t`)
	return s
}

func mustGetBounty(bountyID uint64) *Bounty {
	raw := bountiesByID.Get(seqid.ID(bountyID).String())
	if raw == nil {
		panic("veriledger: bounty not found")
	}
	return raw.(*Bounty)
}

func mustGetSubmission(submissionID uint64) *Submission {
	raw := submissionsByID.Get(seqid.ID(submissionID).String())
	if raw == nil {
		panic("veriledger: submission not found")
	}
	return raw.(*Submission)
}

func commitLookupKey(bountyID uint64, researcher address) string {
	return strconv.FormatUint(bountyID, 10) + "|" + researcher.String()
}

func updateResearcherStats(researcher address, severity string, netUgnot int64) {
	_, rep, err := escrowmath.SeverityWeightBps(severity)
	if err != nil {
		rep = 10
	}
	key := researcher.String()
	raw := leaderboard.Get(key)
	var st *ResearcherStats
	if raw == nil {
		st = &ResearcherStats{Address: researcher}
	} else {
		st = raw.(*ResearcherStats)
	}
	st.VerifiedFindings++
	st.TotalEarnedUgnot += netUgnot
	st.ReputationScore += rep
	leaderboard.Set(key, st)
}
