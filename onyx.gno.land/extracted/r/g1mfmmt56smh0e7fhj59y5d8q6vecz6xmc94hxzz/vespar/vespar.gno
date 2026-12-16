package vespar

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

var (
	admin  address
	judges = [JudgeCount]address{
		address("g1judge1Vespar0000000000000000000000000001"),
		address("g1judge2Vespar0000000000000000000000000002"),
		address("g1judge3Vespar0000000000000000000000000003"),
	}

	nextBountyID    uint64 = 1
	nextReportID    uint64 = 1
	bounties        []*Bounty
	bountyByID      = make(map[uint64]*Bounty)
	reports         []*Report
	reportByID      = make(map[uint64]*Report)
	reportsByBounty = make(map[uint64][]*Report)

	disputesByReport     = make(map[uint64]*Dispute)
	hackerEarnings       = make(map[address]int64)
	ownerPaidOnTime      = make(map[address]uint64)
	totalResolvedPayouts uint64
	totalPaidUGNOT       int64
)

func init(cur realm) {
	admin = cur.Previous().Address()
}

// SetJudges updates the 3 trusted judge addresses. Only the realm admin can call this.
func SetJudges(cur realm, j1, j2, j3 address) {
	if admin != "" && cur.Previous().Address() != admin {
		panic("only admin can update judges")
	}
	if j1 == "" || j2 == "" || j3 == "" {
		panic("judge addresses cannot be empty")
	}
	if j1 == j2 || j1 == j3 || j2 == j3 {
		panic("judge addresses must be distinct")
	}
	judges = [JudgeCount]address{j1, j2, j3}

	chain.Emit(
		"JudgesUpdated",
		"judge1", j1.String(),
		"judge2", j2.String(),
		"judge3", j3.String(),
	)
}

// CreateBounty locks the attached ugnot coins in the realm escrow and creates a new active bounty.
// Callers must attach native ugnot via transaction send (e.g. -send 1000000ugnot).
func CreateBounty(cur realm, title, rules, tiers string) uint64 {
	title = strings.TrimSpace(title)
	rules = strings.TrimSpace(rules)
	tiers = strings.TrimSpace(tiers)

	if title == "" {
		panic("bounty title cannot be empty")
	}
	if rules == "" {
		panic("bounty rules cannot be empty")
	}
	if tiers == "" {
		panic("severity tiers cannot be empty")
	}

	if !cur.Previous().IsUserCall() {
		panic("CreateBounty must be called directly by a user (maketx call)")
	}

	sent := unsafe.OriginSend()
	lockedAmount := sent.AmountOf(DenomUGNOT)
	if lockedAmount <= 0 {
		panic("must attach positive ugnot coins to lock in escrow")
	}

	owner := cur.Previous().Address()
	now := time.Now().Unix()

	bounty := &Bounty{
		ID:                  nextBountyID,
		Owner:               owner,
		Title:               title,
		Rules:               rules,
		LockedAmount:        lockedAmount,
		SeverityTiers:       tiers,
		WithdrawRequestedAt: 0,
		CreatedAt:           now,
		Status:              BountyStatusActive,
	}

	bounties = append(bounties, bounty)
	bountyByID[bounty.ID] = bounty
	nextBountyID++

	chain.Emit(
		"BountyCreated",
		"bounty_id", strconv.FormatUint(bounty.ID, 10),
		"owner", owner.String(),
		"locked_ugnot", strconv.FormatInt(lockedAmount, 10),
		"title", title,
	)

	return bounty.ID
}

// SubmitHash locks in a timestamped SHA-256 hash of a bug hunter's report without revealing the bug.
// Hackers may submit while a bounty is ACTIVE or WITHDRAW_PENDING (during the 7-day timelock).
func SubmitHash(cur realm, bountyID uint64, commitHash string) uint64 {
	bounty, exists := bountyByID[bountyID]
	if !exists {
		panic("bounty not found")
	}
	if bounty.Status == BountyStatusClosed {
		panic("bounty is closed")
	}

	normalizedHash := strings.ToLower(strings.TrimSpace(commitHash))
	if !isValidSHA256Hex(normalizedHash) {
		panic("commitHash must be a valid 64-character hex SHA-256 hash")
	}

	hacker := cur.Previous().Address()
	if hacker == bounty.Owner {
		panic("bounty owner cannot submit a report to their own bounty")
	}

	for _, existing := range reportsByBounty[bountyID] {
		if existing.CommitHash == normalizedHash {
			panic("duplicate commitHash already submitted for this bounty")
		}
	}

	now := time.Now().Unix()
	report := &Report{
		ID:          nextReportID,
		BountyID:    bountyID,
		Hacker:      hacker,
		CommitHash:  normalizedHash,
		SubmittedAt: now,
		Status:      ReportStatusCommitted,
	}

	reports = append(reports, report)
	reportByID[report.ID] = report
	reportsByBounty[bountyID] = append(reportsByBounty[bountyID], report)
	nextReportID++

	chain.Emit(
		"ReportHashSubmitted",
		"report_id", strconv.FormatUint(report.ID, 10),
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"hacker", hacker.String(),
		"commit_hash", normalizedHash,
	)

	return report.ID
}

// ApproveAndPay lets the bounty owner pay a bug hunter directly from the locked bounty escrow.
func ApproveAndPay(cur realm, reportID uint64, amount int64) {
	report, exists := reportByID[reportID]
	if !exists {
		panic("report not found")
	}
	if report.Status != ReportStatusCommitted && report.Status != ReportStatusDisputed {
		panic("report is already finalized")
	}

	bounty, exists := bountyByID[report.BountyID]
	if !exists {
		panic("bounty not found")
	}

	caller := cur.Previous().Address()
	if caller != bounty.Owner {
		panic("only the bounty owner can approve and pay")
	}
	if amount <= 0 {
		panic("payout amount must be positive")
	}
	if amount > bounty.LockedAmount {
		panic("payout amount exceeds locked bounty balance")
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), report.Hacker, chain.Coins{{Denom: DenomUGNOT, Amount: amount}})

	bounty.LockedAmount -= amount
	if bounty.LockedAmount == 0 {
		bounty.Status = BountyStatusClosed
	}

	if d, hasDispute := disputesByReport[reportID]; hasDispute && d.Status == DisputeStatusOpen {
		d.Status = DisputeStatusResolved
		d.ResolvedPayout = amount
	}

	report.Status = ReportStatusPaid
	report.PaidAmount = amount

	hackerEarnings[report.Hacker] += amount
	ownerPaidOnTime[bounty.Owner]++
	totalResolvedPayouts++
	totalPaidUGNOT += amount

	chain.Emit(
		"BountyPaid",
		"bounty_id", strconv.FormatUint(bounty.ID, 10),
		"report_id", strconv.FormatUint(report.ID, 10),
		"owner", bounty.Owner.String(),
		"hacker", report.Hacker.String(),
		"amount_ugnot", strconv.FormatInt(amount, 10),
	)
}

// RequestWithdraw starts the mandatory 7-day anti-rug countdown before the owner can withdraw funds.
func RequestWithdraw(cur realm, bountyID uint64) {
	bounty, exists := bountyByID[bountyID]
	if !exists {
		panic("bounty not found")
	}
	if cur.Previous().Address() != bounty.Owner {
		panic("only the bounty owner can request withdrawal")
	}
	if bounty.Status == BountyStatusClosed || bounty.LockedAmount <= 0 {
		panic("bounty has no locked funds to withdraw")
	}
	if bounty.Status == BountyStatusWithdrawPending || bounty.WithdrawRequestedAt > 0 {
		panic("withdrawal already requested")
	}

	now := time.Now().Unix()
	bounty.WithdrawRequestedAt = now
	bounty.Status = BountyStatusWithdrawPending

	chain.Emit(
		"WithdrawRequested",
		"bounty_id", strconv.FormatUint(bounty.ID, 10),
		"owner", bounty.Owner.String(),
		"requested_at", strconv.FormatInt(now, 10),
		"unlock_at", strconv.FormatInt(now+WithdrawTimelock, 10),
	)
}

// ExecuteWithdraw transfers remaining unlocked funds back to the bounty owner once 7 days have passed
// and there are no active disputes on the bounty.
func ExecuteWithdraw(cur realm, bountyID uint64) {
	bounty, exists := bountyByID[bountyID]
	if !exists {
		panic("bounty not found")
	}
	if cur.Previous().Address() != bounty.Owner {
		panic("only the bounty owner can execute withdrawal")
	}
	if bounty.Status != BountyStatusWithdrawPending || bounty.WithdrawRequestedAt == 0 {
		panic("withdrawal has not been requested")
	}

	now := time.Now().Unix()
	unlockAt := bounty.WithdrawRequestedAt + WithdrawTimelock
	if now < unlockAt {
		panic("7-day withdrawal timelock has not elapsed yet")
	}
	if hasActiveDispute(bountyID) {
		panic("cannot withdraw while an active dispute exists for this bounty")
	}
	if bounty.LockedAmount <= 0 {
		panic("bounty has no locked funds to withdraw")
	}

	amount := bounty.LockedAmount
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), bounty.Owner, chain.Coins{{Denom: DenomUGNOT, Amount: amount}})

	bounty.LockedAmount = 0
	bounty.Status = BountyStatusClosed

	chain.Emit(
		"WithdrawExecuted",
		"bounty_id", strconv.FormatUint(bounty.ID, 10),
		"owner", bounty.Owner.String(),
		"amount_ugnot", strconv.FormatInt(amount, 10),
	)
}

// RevealAndDispute lets the submitting hacker reveal reportText + salt, verifies sha256(reportText + salt)
// against the stored commitHash, and opens a Dispute for 2-of-3 judge voting.
func RevealAndDispute(cur realm, reportID uint64, reportText string, salt string) {
	report, exists := reportByID[reportID]
	if !exists {
		panic("report not found")
	}
	if cur.Previous().Address() != report.Hacker {
		panic("only the submitting hacker can reveal and dispute")
	}
	if report.Status != ReportStatusCommitted {
		panic("report cannot be disputed in its current status")
	}
	if strings.TrimSpace(reportText) == "" {
		panic("reportText cannot be empty")
	}

	sum := sha256.Sum256([]byte(reportText + salt))
	computed := hex.EncodeToString(sum[:])
	if computed != report.CommitHash {
		panic("commit hash mismatch: sha256(reportText + salt) does not match stored commitHash")
	}

	now := time.Now().Unix()
	report.Status = ReportStatusDisputed
	report.RevealedText = reportText

	dispute := &Dispute{
		ReportID:     reportID,
		BountyID:     report.BountyID,
		Hacker:       report.Hacker,
		RevealedText: reportText,
		OpenedAt:     now,
		Votes:        make(map[address]JudgeVoteRecord),
		Status:       DisputeStatusOpen,
	}
	disputesByReport[reportID] = dispute

	chain.Emit(
		"DisputeOpened",
		"report_id", strconv.FormatUint(reportID, 10),
		"bounty_id", strconv.FormatUint(report.BountyID, 10),
		"hacker", report.Hacker.String(),
	)
}

// JudgeVote lets one of the 3 trusted judges vote on an open dispute.
// When 2 of 3 judges approve, payoutAmount is automatically transferred from escrow to the hacker.
func JudgeVote(cur realm, reportID uint64, approve bool, payoutAmount int64) {
	judge := cur.Previous().Address()
	if !isJudge(judge) {
		panic("caller is not a trusted judge")
	}

	dispute, exists := disputesByReport[reportID]
	if !exists {
		panic("dispute not found")
	}
	if dispute.Status != DisputeStatusOpen {
		panic("dispute is already closed")
	}
	if _, voted := dispute.Votes[judge]; voted {
		panic("judge has already voted on this dispute")
	}

	report := reportByID[reportID]
	bounty := bountyByID[report.BountyID]

	if approve {
		if payoutAmount <= 0 {
			panic("approved payout amount must be positive")
		}
		if payoutAmount > bounty.LockedAmount {
			panic("approved payout amount exceeds locked bounty balance")
		}
	} else {
		payoutAmount = 0
	}

	dispute.Votes[judge] = JudgeVoteRecord{
		Approve:      approve,
		PayoutAmount: payoutAmount,
		VotedAt:      time.Now().Unix(),
	}

	chain.Emit(
		"JudgeVoted",
		"report_id", strconv.FormatUint(reportID, 10),
		"judge", judge.String(),
		"approve", strconv.FormatBool(approve),
		"payout_ugnot", strconv.FormatInt(payoutAmount, 10),
	)

	var approvals, rejections int
	for _, v := range dispute.Votes {
		if v.Approve {
			approvals++
		} else {
			rejections++
		}
	}

	if approvals >= JudgeQuorum {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), report.Hacker, chain.Coins{{Denom: DenomUGNOT, Amount: payoutAmount}})

		bounty.LockedAmount -= payoutAmount
		if bounty.LockedAmount == 0 {
			bounty.Status = BountyStatusClosed
		}

		dispute.Status = DisputeStatusResolved
		dispute.ResolvedPayout = payoutAmount
		report.Status = ReportStatusResolved
		report.PaidAmount = payoutAmount

		hackerEarnings[report.Hacker] += payoutAmount
		totalResolvedPayouts++
		totalPaidUGNOT += payoutAmount

		chain.Emit(
			"DisputeResolved",
			"report_id", strconv.FormatUint(reportID, 10),
			"bounty_id", strconv.FormatUint(bounty.ID, 10),
			"hacker", report.Hacker.String(),
			"payout_ugnot", strconv.FormatInt(payoutAmount, 10),
		)
	} else if rejections >= JudgeQuorum {
		dispute.Status = DisputeStatusRejected
		report.Status = ReportStatusRejected

		chain.Emit(
			"DisputeRejected",
			"report_id", strconv.FormatUint(reportID, 10),
			"bounty_id", strconv.FormatUint(bounty.ID, 10),
			"hacker", report.Hacker.String(),
		)
	}
}

// --- Read-only getters ---

func GetBounty(id uint64) *Bounty {
	return bountyByID[id]
}

func GetReport(id uint64) *Report {
	return reportByID[id]
}

func GetBountyReports(bountyID uint64) []*Report {
	return reportsByBounty[bountyID]
}

func GetDispute(reportID uint64) *Dispute {
	return disputesByReport[reportID]
}

func GetHackerEarnings(hacker address) int64 {
	return hackerEarnings[hacker]
}

func GetOwnerPaidOnTime(owner address) uint64 {
	return ownerPaidOnTime[owner]
}

func GetJudges() [JudgeCount]address {
	return judges
}

func TotalLockedUGNOT() int64 {
	var total int64
	for _, b := range bounties {
		if b.Status == BountyStatusActive || b.Status == BountyStatusWithdrawPending {
			total += b.LockedAmount
		}
	}
	return total
}

func TotalResolvedPayouts() uint64 {
	return totalResolvedPayouts
}

func TotalPaidUGNOT() int64 {
	return totalPaidUGNOT
}

func isJudge(addr address) bool {
	for _, j := range judges {
		if j == addr {
			return true
		}
	}
	return false
}

func hasActiveDispute(bountyID uint64) bool {
	for _, r := range reportsByBounty[bountyID] {
		if d, ok := disputesByReport[r.ID]; ok && d.Status == DisputeStatusOpen {
			return true
		}
	}
	return false
}

func isValidSHA256Hex(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isDigit := c >= '0' && c <= '9'
		isHexLower := c >= 'a' && c <= 'f'
		if !isDigit && !isHexLower {
			return false
		}
	}
	return true
}
