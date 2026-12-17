package vespar

import (
	"chain"
	"chain/banker"
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"testing"
)

const (
	testOwnerAddr  = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testHackerAddr = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	testOtherAddr  = address("g1vh7krmhyjva5xwqnlv5p8u2a5satrlxzagqq00")
	testJudge1     = address("g1judge1Vespar0000000000000000000000000001")
	testJudge2     = address("g1judge2Vespar0000000000000000000000000002")
	testJudge3     = address("g1judge3Vespar0000000000000000000000000003")
	validSHA256    = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
	validSHA256Alt = "2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae"
)

func resetState() {
	admin = testOwnerAddr
	judges = [JudgeCount]address{testJudge1, testJudge2, testJudge3}
	nextBountyID = 1
	nextReportID = 1
	bounties = nil
	bountyByID = make(map[uint64]*Bounty)
	reports = nil
	reportByID = make(map[uint64]*Report)
	reportsByBounty = make(map[uint64][]*Report)
	disputesByReport = make(map[uint64]*Dispute)
	judgeHistory = nil
	judgeVoteCounts = make(map[address]uint64)
	hackerEarnings = make(map[address]int64)
	ownerPaidOnTime = make(map[address]uint64)
	totalResolvedPayouts = 0
	totalPaidUGNOT = 0
}

func sha256Hex(reportText, salt string) string {
	sum := sha256.Sum256([]byte(reportText + salt))
	return hex.EncodeToString(sum[:])
}

func assertPanics(t *testing.T, fn func(), wantSubstr string) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected panic containing %q, but function did not panic", wantSubstr)
	}
	msg, ok := r.(string)
	if !ok {
		t.Fatalf("expected string panic containing %q, got %T: %v", wantSubstr, r, r)
	}
	if !strings.Contains(msg, wantSubstr) {
		t.Fatalf("expected panic containing %q, got %q", wantSubstr, msg)
	}
}

// fundAndCreateBounty mints ugnot into the realm's bank balance (simulating coin deposit on send)
// and creates a bounty owned by testOwnerAddr.
func fundAndCreateBounty(cur realm, amount int64, title, rules, tiers string) uint64 {
	testing.IssueCoins(cur.Address(), chain.Coins{{Denom: DenomUGNOT, Amount: amount}})
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: amount}})
	id := CreateBounty(cross(cur), title, rules, tiers)
	testing.SetOriginSend(nil)
	return id
}

// --- Day 1 Tests ---

func TestCreateBountySuccess(cur realm, t *testing.T) {
	resetState()

	id := fundAndCreateBounty(
		cur,
		5_000_000,
		"DEX Router Reentrancy Audit",
		"Report critical/high vulnerabilities in r/dex/router. No DoS attacks.",
		"Critical: 3 GNOT | High: 1.5 GNOT | Medium: 0.5 GNOT",
	)

	if id != 1 {
		t.Fatalf("expected bounty ID 1, got %d", id)
	}

	b := GetBounty(id)
	if b == nil {
		t.Fatalf("expected bounty #1 to exist")
	}
	if b.Owner != testOwnerAddr {
		t.Fatalf("expected owner %s, got %s", testOwnerAddr, b.Owner)
	}
	if b.LockedAmount != 5_000_000 {
		t.Fatalf("expected locked amount 5000000 ugnot, got %d", b.LockedAmount)
	}
	if b.Status != BountyStatusActive {
		t.Fatalf("expected status %s, got %s", BountyStatusActive, b.Status)
	}
	if b.WithdrawRequestedAt != 0 {
		t.Fatalf("expected WithdrawRequestedAt to be 0, got %d", b.WithdrawRequestedAt)
	}
	if TotalLockedUGNOT() != 5_000_000 {
		t.Fatalf("expected total locked 5000000, got %d", TotalLockedUGNOT())
	}
}

func TestCreateBountyRequiresPositiveUGNOT(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	testing.SetOriginSend(nil)

	assertPanics(t, func() {
		CreateBounty(cross(cur), "Unfunded Bounty", "Rules", "Critical: 1 GNOT")
	}, "must attach positive ugnot")
}

func TestCreateBountyRequiresNonEmptyFields(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1_000_000}})

	assertPanics(t, func() {
		CreateBounty(cross(cur), "   ", "Rules", "Critical: 1 GNOT")
	}, "title cannot be empty")

	assertPanics(t, func() {
		CreateBounty(cross(cur), "Title", "", "Critical: 1 GNOT")
	}, "rules cannot be empty")

	assertPanics(t, func() {
		CreateBounty(cross(cur), "Title", "Rules", "  ")
	}, "severity tiers cannot be empty")
}

func TestSubmitHashSuccess(cur realm, t *testing.T) {
	resetState()

	bountyID := fundAndCreateBounty(cur, 10_000_000, "Lending Pool Escrow", "Core vault invariants.", "Critical: 10 GNOT")

	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	testing.SetOriginSend(nil)

	reportID := SubmitHash(cross(cur), bountyID, strings.ToUpper(validSHA256))
	if reportID != 1 {
		t.Fatalf("expected report ID 1, got %d", reportID)
	}

	r := GetReport(reportID)
	if r == nil {
		t.Fatalf("expected report #1 to exist")
	}
	if r.BountyID != bountyID {
		t.Fatalf("expected bountyID %d, got %d", bountyID, r.BountyID)
	}
	if r.Hacker != testHackerAddr {
		t.Fatalf("expected hacker %s, got %s", testHackerAddr, r.Hacker)
	}
	if r.CommitHash != validSHA256 {
		t.Fatalf("expected normalized hash %s, got %s", validSHA256, r.CommitHash)
	}
	if r.Status != ReportStatusCommitted {
		t.Fatalf("expected report status %s, got %s", ReportStatusCommitted, r.Status)
	}
}

func TestSubmitHashValidation(cur realm, t *testing.T) {
	resetState()

	bountyID := fundAndCreateBounty(cur, 2_500_000, "Bridge Guard", "Verify cross-chain proofs.", "Critical: 2.5 GNOT")

	// Owner cannot submit to own bounty
	assertPanics(t, func() {
		SubmitHash(cross(cur), bountyID, validSHA256)
	}, "bounty owner cannot submit")

	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)

	assertPanics(t, func() {
		SubmitHash(cross(cur), 999, validSHA256)
	}, "bounty not found")

	assertPanics(t, func() {
		SubmitHash(cross(cur), bountyID, "deadbeef")
	}, "64-character hex SHA-256")

	assertPanics(t, func() {
		SubmitHash(cross(cur), bountyID, strings.Repeat("z", 64))
	}, "64-character hex SHA-256")

	SubmitHash(cross(cur), bountyID, validSHA256)

	assertPanics(t, func() {
		SubmitHash(cross(cur), bountyID, validSHA256)
	}, "duplicate commitHash")

	id2 := SubmitHash(cross(cur), bountyID, validSHA256Alt)
	if id2 != 2 {
		t.Fatalf("expected second report ID 2, got %d", id2)
	}
}

// --- Day 2 Tests ---

func TestApproveAndPayHonestPayout(cur realm, t *testing.T) {
	resetState()

	roBanker := banker.NewReadonlyBanker()
	hackerBalBefore := roBanker.GetCoin(testHackerAddr, DenomUGNOT)

	bountyID := fundAndCreateBounty(cur, 5_000_000, "Vault Audit", "Find rounding exploits.", "Critical: 5 GNOT")

	// Hacker submits report hash
	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	reportID := SubmitHash(cross(cur), bountyID, validSHA256)

	// Non-owner cannot approve and pay
	assertPanics(t, func() {
		ApproveAndPay(cross(cur), reportID, 3_000_000)
	}, "only the bounty owner")

	// Owner cannot pay more than locked balance
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	assertPanics(t, func() {
		ApproveAndPay(cross(cur), reportID, 6_000_000)
	}, "exceeds locked bounty balance")

	// Owner approves and pays 3 GNOT
	ApproveAndPay(cross(cur), reportID, 3_000_000)

	hackerBalAfter := roBanker.GetCoin(testHackerAddr, DenomUGNOT)
	if hackerBalAfter-hackerBalBefore != 3_000_000 {
		t.Fatalf("expected hacker to receive 3000000 ugnot, got %d", hackerBalAfter-hackerBalBefore)
	}

	b := GetBounty(bountyID)
	if b.LockedAmount != 2_000_000 {
		t.Fatalf("expected remaining locked balance 2000000, got %d", b.LockedAmount)
	}

	r := GetReport(reportID)
	if r.Status != ReportStatusPaid {
		t.Fatalf("expected report status %q, got %q", ReportStatusPaid, r.Status)
	}
	if r.PaidAmount != 3_000_000 {
		t.Fatalf("expected report PaidAmount 3000000, got %d", r.PaidAmount)
	}
	if GetHackerEarnings(testHackerAddr) != 3_000_000 {
		t.Fatalf("expected hacker total earnings 3000000, got %d", GetHackerEarnings(testHackerAddr))
	}
	if GetOwnerPaidOnTime(testOwnerAddr) != 1 {
		t.Fatalf("expected owner Paid On Time count 1, got %d", GetOwnerPaidOnTime(testOwnerAddr))
	}
	if TotalResolvedPayouts() != 1 || TotalPaidUGNOT() != 3_000_000 {
		t.Fatalf("unexpected payout totals: count=%d paid=%d", TotalResolvedPayouts(), TotalPaidUGNOT())
	}
}

func TestWithdrawTimelockEarlyFailsAndAfter7DaysPasses(cur realm, t *testing.T) {
	resetState()

	roBanker := banker.NewReadonlyBanker()
	ownerBalBefore := roBanker.GetCoin(testOwnerAddr, DenomUGNOT)

	bountyID := fundAndCreateBounty(cur, 4_000_000, "Timelock Test Bounty", "Standard scope.", "High: 4 GNOT")

	// Cannot execute withdraw before requesting it
	assertPanics(t, func() {
		ExecuteWithdraw(cross(cur), bountyID)
	}, "withdrawal has not been requested")

	// Non-owner cannot request withdraw
	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	assertPanics(t, func() {
		RequestWithdraw(cross(cur), bountyID)
	}, "only the bounty owner")

	// Owner requests withdraw (starts 7-day countdown)
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	RequestWithdraw(cross(cur), bountyID)

	b := GetBounty(bountyID)
	if b.Status != BountyStatusWithdrawPending || b.WithdrawRequestedAt == 0 {
		t.Fatalf("expected WITHDRAW_PENDING with non-zero timestamp, got status=%s ts=%d", b.Status, b.WithdrawRequestedAt)
	}

	// Executing immediately MUST fail
	assertPanics(t, func() {
		ExecuteWithdraw(cross(cur), bountyID)
	}, "7-day withdrawal timelock has not elapsed")

	// Advance 3 days (5s per height -> 51840 heights): still MUST fail
	testing.SkipHeights((3 * 24 * 60 * 60) / 5)
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	assertPanics(t, func() {
		ExecuteWithdraw(cross(cur), bountyID)
	}, "7-day withdrawal timelock has not elapsed")

	// Advance 4 more days (total 7 days): MUST pass
	testing.SkipHeights((4 * 24 * 60 * 60) / 5)
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	ExecuteWithdraw(cross(cur), bountyID)

	ownerBalAfter := roBanker.GetCoin(testOwnerAddr, DenomUGNOT)
	if ownerBalAfter-ownerBalBefore != 4_000_000 {
		t.Fatalf("expected owner to withdraw 4000000 ugnot, got %d", ownerBalAfter-ownerBalBefore)
	}

	b = GetBounty(bountyID)
	if b.LockedAmount != 0 || b.Status != BountyStatusClosed {
		t.Fatalf("expected bounty closed with 0 locked, got status=%s locked=%d", b.Status, b.LockedAmount)
	}
}

func TestWithdrawBlockedByActiveDispute(cur realm, t *testing.T) {
	resetState()

	bountyID := fundAndCreateBounty(cur, 3_000_000, "Anti-Rug Bounty", "Vault logic.", "Critical: 3 GNOT")

	reportText := "Integer overflow in share minting allows draining vault."
	salt := "s3cr3t-salt-42"
	commitHash := sha256Hex(reportText, salt)

	// Owner requests withdraw
	RequestWithdraw(cross(cur), bountyID)

	// Hacker submits hash and opens a dispute during the 7-day window
	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	reportID := SubmitHash(cross(cur), bountyID, commitHash)
	RevealAndDispute(cross(cur), reportID, reportText, salt)

	// Fast-forward past 7 days
	testing.SkipHeights((WithdrawTimelock / 5) + 10)
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)

	// ExecuteWithdraw MUST fail while dispute is open
	assertPanics(t, func() {
		ExecuteWithdraw(cross(cur), bountyID)
	}, "active dispute exists")
}

func TestRevealAndDisputeAndJudgeVotePayout(cur realm, t *testing.T) {
	resetState()

	roBanker := banker.NewReadonlyBanker()
	hackerBalBefore := roBanker.GetCoin(testHackerAddr, DenomUGNOT)

	bountyID := fundAndCreateBounty(cur, 6_000_000, "Oracle Manipulation Bounty", "Price feed safety.", "Critical: 4 GNOT")

	reportText := "TWAP window can be manipulated in a single block to borrow unbacked funds."
	salt := "Vespar-salt-99"
	commitHash := sha256Hex(reportText, salt)

	// Hacker commits hash
	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	reportID := SubmitHash(cross(cur), bountyID, commitHash)

	// Fake reveal (wrong text) MUST fail
	assertPanics(t, func() {
		RevealAndDispute(cross(cur), reportID, "Completely fake bug report", salt)
	}, "commit hash mismatch")

	// Fake reveal (wrong salt) MUST fail
	assertPanics(t, func() {
		RevealAndDispute(cross(cur), reportID, reportText, "wrong-salt")
	}, "commit hash mismatch")

	// Valid reveal opens Dispute
	RevealAndDispute(cross(cur), reportID, reportText, salt)

	d := GetDispute(reportID)
	if d == nil || d.Status != DisputeStatusOpen {
		t.Fatalf("expected open dispute for report #%d", reportID)
	}
	if d.RevealedText != reportText {
		t.Fatalf("expected stored revealed text %q, got %q", reportText, d.RevealedText)
	}

	// Non-judge cannot vote
	testing.SetRealm(testing.NewUserRealm(testOtherAddr))
	testing.SetOriginCaller(testOtherAddr)
	assertPanics(t, func() {
		JudgeVote(cross(cur), reportID, true, 4_000_000)
	}, "not a trusted judge")

	// Judge 1 votes approve (1/3 — not yet resolved)
	testing.SetRealm(testing.NewUserRealm(testJudge1))
	testing.SetOriginCaller(testJudge1)
	JudgeVote(cross(cur), reportID, true, 4_000_000)

	if d.Status != DisputeStatusOpen {
		t.Fatalf("expected dispute to remain OPEN after 1/3 vote, got %s", d.Status)
	}

	// Judge 1 cannot vote twice
	assertPanics(t, func() {
		JudgeVote(cross(cur), reportID, true, 4_000_000)
	}, "already voted")

	// Judge 2 votes approve (2/3 quorum -> automatic payout!)
	testing.SetRealm(testing.NewUserRealm(testJudge2))
	testing.SetOriginCaller(testJudge2)
	JudgeVote(cross(cur), reportID, true, 4_000_000)

	hackerBalAfter := roBanker.GetCoin(testHackerAddr, DenomUGNOT)
	if hackerBalAfter-hackerBalBefore != 4_000_000 {
		t.Fatalf("expected hacker to receive 4000000 ugnot from judge payout, got %d", hackerBalAfter-hackerBalBefore)
	}

	if d.Status != DisputeStatusResolved || d.ResolvedPayout != 4_000_000 {
		t.Fatalf("expected dispute RESOLVED with 4000000 payout, got status=%s payout=%d", d.Status, d.ResolvedPayout)
	}
	r := GetReport(reportID)
	if r.Status != ReportStatusResolved || r.PaidAmount != 4_000_000 {
		t.Fatalf("expected report RESOLVED with 4000000 paid, got status=%s paid=%d", r.Status, r.PaidAmount)
	}
	b := GetBounty(bountyID)
	if b.LockedAmount != 2_000_000 {
		t.Fatalf("expected 2000000 ugnot remaining in bounty, got %d", b.LockedAmount)
	}
	if GetHackerEarnings(testHackerAddr) != 4_000_000 {
		t.Fatalf("expected hacker earnings 4000000, got %d", GetHackerEarnings(testHackerAddr))
	}
}

func TestRenderHomeAndSingleBounty(cur realm, t *testing.T) {
	resetState()

	emptyOut := Render("")
	if !strings.Contains(emptyOut, "No active bounties yet") {
		t.Fatalf("expected empty state message, got:\n%s", emptyOut)
	}

	bountyID := fundAndCreateBounty(cur, 2_500_000, "Staking Vault", "No unauthorized withdrawals.", "Critical: 2.5 GNOT")

	reportText := "Unchecked delegation overflow in Staking Vault"
	salt := "salt123"
	commitHash := sha256Hex(reportText, salt)

	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	reportID := SubmitHash(cross(cur), bountyID, commitHash)
	RevealAndDispute(cross(cur), reportID, reportText, salt)

	homeOut := Render("")
	if !strings.Contains(homeOut, "Total GNOT Locked") || !strings.Contains(homeOut, "2.5 GNOT") {
		t.Fatalf("expected total locked GNOT in home Render, got:\n%s", homeOut)
	}
	if !strings.Contains(homeOut, "("+realmWebPath+":bounty/1)") {
		t.Fatalf("expected clickable bounty link in home Render, got:\n%s", homeOut)
	}
	if !strings.Contains(homeOut, "Resolved Payouts") {
		t.Fatalf("expected resolved payouts summary in home Render, got:\n%s", homeOut)
	}

	detailOut := Render("bounty/1")
	if !strings.Contains(detailOut, "Bounty #1: Staking Vault") {
		t.Fatalf("expected detail header, got:\n%s", detailOut)
	}
	if !strings.Contains(detailOut, "Withdrawal Countdown") {
		t.Fatalf("expected withdrawal countdown section, got:\n%s", detailOut)
	}
	if !strings.Contains(detailOut, reportText) {
		t.Fatalf("expected revealed dispute text in detail view, got:\n%s", detailOut)
	}
}

// --- Anti-Lowball Severity Escalation & Judge Transparency Tests ---

func TestSeverityEscalationAntiLowballApproved(cur realm, t *testing.T) {
	resetState()

	roBanker := banker.NewReadonlyBanker()
	hackerBalBefore := roBanker.GetCoin(testHackerAddr, DenomUGNOT)

	bountyID := fundAndCreateBounty(cur, 10_000_000, "AMM Pool Escrow", "Core swap invariants.", "Critical: 5 GNOT | Low: 1 GNOT")

	reportText := "[Critical] Unchecked invariant allows draining pool reserves"
	salt := "anti-lowball-salt"
	commitHash := sha256Hex(reportText, salt)

	// Hacker commits hash
	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	reportID := SubmitHash(cross(cur), bountyID, commitHash)

	// Owner tries to lowball by paying only 1 GNOT (Low) for a Critical bug
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	ApproveAndPay(cross(cur), reportID, 1_000_000)

	if GetOwnerPaidOnTime(testOwnerAddr) != 1 {
		t.Fatalf("expected initial Paid On Time 1, got %d", GetOwnerPaidOnTime(testOwnerAddr))
	}

	// Hacker escalates within 7-day window via RevealAndDispute
	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	RevealAndDispute(cross(cur), reportID, reportText, salt)

	d := GetDispute(reportID)
	if d == nil || !d.IsEscalation || d.PriorPaid != 1_000_000 {
		t.Fatalf("expected escalation dispute with PriorPaid 1000000, got %+v", d)
	}

	// Judge cannot approve a total payout <= prior paid amount
	testing.SetRealm(testing.NewUserRealm(testJudge1))
	testing.SetOriginCaller(testJudge1)
	assertPanics(t, func() {
		JudgeVote(cross(cur), reportID, true, 1_000_000)
	}, "must exceed prior paid amount")

	// 2 of 3 judges rule the bug is truly Critical (5 GNOT total -> 4 GNOT remaining top-up)
	JudgeVote(cross(cur), reportID, true, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(testJudge2))
	testing.SetOriginCaller(testJudge2)
	JudgeVote(cross(cur), reportID, true, 5_000_000)

	// Hacker must have received 1 GNOT + 4 GNOT delta = 5 GNOT total (no double-pay)
	hackerBalAfter := roBanker.GetCoin(testHackerAddr, DenomUGNOT)
	if hackerBalAfter-hackerBalBefore != 5_000_000 {
		t.Fatalf("expected hacker total gain 5000000 ugnot, got %d", hackerBalAfter-hackerBalBefore)
	}
	if GetReport(reportID).PaidAmount != 5_000_000 {
		t.Fatalf("expected report PaidAmount 5000000, got %d", GetReport(reportID).PaidAmount)
	}
	if d.ResolvedPayout != 4_000_000 {
		t.Fatalf("expected dispute ResolvedPayout delta 4000000, got %d", d.ResolvedPayout)
	}
	if GetBounty(bountyID).LockedAmount != 5_000_000 {
		t.Fatalf("expected remaining locked 5000000, got %d", GetBounty(bountyID).LockedAmount)
	}
	// Unearned Paid On Time credit must be revoked
	if GetOwnerPaidOnTime(testOwnerAddr) != 0 {
		t.Fatalf("expected owner Paid On Time revoked to 0, got %d", GetOwnerPaidOnTime(testOwnerAddr))
	}
}

func TestSeverityEscalationRightfulDowngradeRejected(cur realm, t *testing.T) {
	resetState()

	roBanker := banker.NewReadonlyBanker()
	hackerBalBefore := roBanker.GetCoin(testHackerAddr, DenomUGNOT)

	bountyID := fundAndCreateBounty(cur, 10_000_000, "DAO Treasury", "Governance rules.", "Critical: 5 GNOT | Low: 1 GNOT")

	reportText := "[Critical] Minor UI rounding display glitch"
	salt := "downgrade-salt"
	commitHash := sha256Hex(reportText, salt)

	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	reportID := SubmitHash(cross(cur), bountyID, commitHash)

	// Owner rightfully pays Low (1 GNOT)
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	ApproveAndPay(cross(cur), reportID, 1_000_000)

	// Hacker escalates anyway
	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	RevealAndDispute(cross(cur), reportID, reportText, salt)

	// 2 of 3 judges reject escalation (upholding owner's Low rating)
	testing.SetRealm(testing.NewUserRealm(testJudge1))
	testing.SetOriginCaller(testJudge1)
	JudgeVote(cross(cur), reportID, false, 0)
	testing.SetRealm(testing.NewUserRealm(testJudge2))
	testing.SetOriginCaller(testJudge2)
	JudgeVote(cross(cur), reportID, false, 0)

	if GetReport(reportID).Status != ReportStatusPaid {
		t.Fatalf("expected report restored to Paid, got %s", GetReport(reportID).Status)
	}
	if roBanker.GetCoin(testHackerAddr, DenomUGNOT)-hackerBalBefore != 1_000_000 {
		t.Fatalf("expected no extra funds paid on rejected escalation")
	}
	if GetOwnerPaidOnTime(testOwnerAddr) != 1 {
		t.Fatalf("expected owner Paid On Time preserved at 1, got %d", GetOwnerPaidOnTime(testOwnerAddr))
	}
}

func TestSeverityEscalationAfter7DaysFails(cur realm, t *testing.T) {
	resetState()

	bountyID := fundAndCreateBounty(cur, 5_000_000, "Bridge Escrow", "Bridge scope.", "Critical: 5 GNOT")

	reportText := "Nonce reuse bug"
	salt := "expiry-salt"
	commitHash := sha256Hex(reportText, salt)

	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	reportID := SubmitHash(cross(cur), bountyID, commitHash)

	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	ApproveAndPay(cross(cur), reportID, 1_000_000)

	// Fast-forward past 7-day escalation window
	testing.SkipHeights((EscalationWindow / 5) + 10)
	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)

	assertPanics(t, func() {
		RevealAndDispute(cross(cur), reportID, reportText, salt)
	}, "7-day severity escalation window has expired")
}

func TestJudgeHistoryAndAntiMidDisputeFreeze(cur realm, t *testing.T) {
	resetState()

	newJ1 := address("g1newjudge1Vespar0000000000000000000000001")
	newJ2 := address("g1newjudge2Vespar0000000000000000000000002")
	newJ3 := address("g1newjudge3Vespar0000000000000000000000003")

	// Rotate judges when no dispute is open -> succeeds and logs immutable history
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	SetJudges(cross(cur), newJ1, newJ2, newJ3)

	hist := GetJudgeHistory()
	if len(hist) != 1 {
		t.Fatalf("expected 1 judge history entry, got %d", len(hist))
	}
	if hist[0].OldJudges[0] != testJudge1 || hist[0].NewJudges[0] != newJ1 {
		t.Fatalf("unexpected judge history entry: %+v", hist[0])
	}

	judgesOut := Render("judges")
	if !strings.Contains(judgesOut, newJ1.String()) || !strings.Contains(judgesOut, "Immutable Judge Change History") {
		t.Fatalf("expected rotated judge and history in Render(judges), got:\n%s", judgesOut)
	}

	// Now open a dispute and verify SetJudges is FROZEN on-chain
	bountyID := fundAndCreateBounty(cur, 4_000_000, "Governance Vault", "Scope.", "Critical: 4 GNOT")
	reportText := "Quorum bypass in proposal tally"
	salt := "freeze-salt"
	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	reportID := SubmitHash(cross(cur), bountyID, sha256Hex(reportText, salt))
	RevealAndDispute(cross(cur), reportID, reportText, salt)

	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	assertPanics(t, func() {
		SetJudges(cross(cur), testJudge1, testJudge2, testJudge3)
	}, "cannot change judges while an active dispute is open")

	lockedOut := Render("judges")
	if !strings.Contains(lockedOut, "LOCKED") {
		t.Fatalf("expected LOCKED panel status in Render(judges) during active dispute, got:\n%s", lockedOut)
	}
}

func TestSubmissionSlotLimitAndRefundOnPayout(cur realm, t *testing.T) {
	resetState()

	bountyID := fundAndCreateBounty(cur, 10_000_000, "Slot Limit Vault", "Core invariants.", "Critical: 5 GNOT")

	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)

	// New Scout hunter gets 3 starter active submission slots
	h1 := sha256Hex("bug-1", "s1")
	h2 := sha256Hex("bug-2", "s2")
	h3 := sha256Hex("bug-3", "s3")
	h4 := sha256Hex("bug-4", "s4")

	r1 := SubmitHash(cross(cur), bountyID, h1)
	SubmitHash(cross(cur), bountyID, h2)
	SubmitHash(cross(cur), bountyID, h3)

	active, maxSlots, rank := GetHackerSlotStatus(testHackerAddr)
	if active != 3 || maxSlots != ScoutMaxSlots || rank != "Scout" {
		t.Fatalf("expected Scout 3/3 active slots, got %s %d/%d", rank, active, maxSlots)
	}

	// 4th simultaneous pending submission MUST fail (anti-spam protection)
	assertPanics(t, func() {
		SubmitHash(cross(cur), bountyID, h4)
	}, "active submission slot limit reached")

	// Owner confirms & pays Report #1 -> slot immediately refunded AND hunter promoted to Researcher (5 slots)
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	ApproveAndPay(cross(cur), r1, 2_000_000)

	active, maxSlots, rank = GetHackerSlotStatus(testHackerAddr)
	if active != 2 || maxSlots != ResearcherSlots || rank != "Researcher" {
		t.Fatalf("expected Researcher 2/5 active slots after valid payout, got %s %d/%d", rank, active, maxSlots)
	}

	// Now 4th submission succeeds cleanly
	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	r4 := SubmitHash(cross(cur), bountyID, h4)
	if r4 != 4 {
		t.Fatalf("expected report ID 4 after slot refund, got %d", r4)
	}
}

func TestPauseAndResumeBounty(cur realm, t *testing.T) {
	resetState()

	bountyID := fundAndCreateBounty(cur, 8_000_000, "Migration Vault", "Vault scope.", "Critical: 4 GNOT")

	// Hacker submits Report #1 while bounty is ACTIVE
	reportText := "Pre-pause rounding issue"
	salt := "pause-salt"
	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	r1 := SubmitHash(cross(cur), bountyID, sha256Hex(reportText, salt))

	// Non-owner cannot pause
	assertPanics(t, func() {
		PauseBounty(cross(cur), bountyID)
	}, "only the bounty owner can pause this bounty")

	// Owner pauses bounty during 5-day GitHub migration
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	PauseBounty(cross(cur), bountyID)

	if GetBounty(bountyID).Status != BountyStatusPaused {
		t.Fatalf("expected status PAUSED, got %s", GetBounty(bountyID).Status)
	}
	if TotalLockedUGNOT() != 8_000_000 {
		t.Fatalf("expected paused bounty funds still counted in TotalLockedUGNOT, got %d", TotalLockedUGNOT())
	}

	// New submissions MUST be rejected while PAUSED
	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	assertPanics(t, func() {
		SubmitHash(cross(cur), bountyID, sha256Hex("new-bug-during-pause", "s2"))
	}, "bounty is currently paused")

	// Pre-pause report MUST still be disputable/payable while PAUSED (anti-rug protection)
	RevealAndDispute(cross(cur), r1, reportText, salt)
	if GetDispute(r1) == nil || GetDispute(r1).Status != DisputeStatusOpen {
		t.Fatalf("expected pre-pause report to remain disputable while paused")
	}

	// Owner resumes bounty after migration finishes
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	ResumeBounty(cross(cur), bountyID)
	if GetBounty(bountyID).Status != BountyStatusActive {
		t.Fatalf("expected status ACTIVE after resume, got %s", GetBounty(bountyID).Status)
	}

	// New submissions succeed again once ACTIVE
	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	r2 := SubmitHash(cross(cur), bountyID, sha256Hex("post-migration-bug", "s3"))
	if r2 != 2 {
		t.Fatalf("expected report ID 2 after resume, got %d", r2)
	}
}

func TestJudgeVoteConservativeFloorBlocksRogueInflation(cur realm, t *testing.T) {
	resetState()

	roBanker := banker.NewReadonlyBanker()
	hackerBalBefore := roBanker.GetCoin(testHackerAddr, DenomUGNOT)

	bountyID := fundAndCreateBounty(cur, 10_000_000, "Rogue Guard Vault", "Scope.", "Critical: 10 GNOT")
	reportText := "Medium rounding issue"
	salt := "floor-salt"

	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	reportID := SubmitHash(cross(cur), bountyID, sha256Hex(reportText, salt))
	RevealAndDispute(cross(cur), reportID, reportText, salt)

	// Judge #1 approves 2 GNOT
	testing.SetRealm(testing.NewUserRealm(testJudge1))
	testing.SetOriginCaller(testJudge1)
	JudgeVote(cross(cur), reportID, true, 2_000_000)

	// Rogue Judge #2 tries to drain 9 GNOT on the 2nd vote -> MUST pay conservative floor (2 GNOT), NOT 9 GNOT!
	testing.SetRealm(testing.NewUserRealm(testJudge2))
	testing.SetOriginCaller(testJudge2)
	JudgeVote(cross(cur), reportID, true, 9_000_000)

	hackerBalAfter := roBanker.GetCoin(testHackerAddr, DenomUGNOT)
	if hackerBalAfter-hackerBalBefore != 2_000_000 {
		t.Fatalf("expected conservative floor payout 2000000 ugnot, got %d", hackerBalAfter-hackerBalBefore)
	}
	if GetBounty(bountyID).LockedAmount != 8_000_000 {
		t.Fatalf("expected 8000000 ugnot remaining safely in escrow, got %d", GetBounty(bountyID).LockedAmount)
	}
}

func TestApproveAndPayBlockedDuringOpenDispute(cur realm, t *testing.T) {
	resetState()

	bountyID := fundAndCreateBounty(cur, 5_000_000, "No-Hijack Vault", "Scope.", "Critical: 5 GNOT")
	reportText := "Critical auth bypass"
	salt := "no-hijack-salt"

	testing.SetRealm(testing.NewUserRealm(testHackerAddr))
	testing.SetOriginCaller(testHackerAddr)
	reportID := SubmitHash(cross(cur), bountyID, sha256Hex(reportText, salt))
	RevealAndDispute(cross(cur), reportID, reportText, salt)

	// Malicious protocol tries to pay 1 ugnot to force-close the open dispute -> MUST PANIC!
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	assertPanics(t, func() {
		ApproveAndPay(cross(cur), reportID, 1)
	}, "report is in active dispute")
}

func TestTopUpBountyAndCancelWithdraw(cur realm, t *testing.T) {
	resetState()

	bountyID := fundAndCreateBounty(cur, 3_000_000, "Growing Vault", "Scope.", "Critical: 3 GNOT")

	// Top up with an additional 5 GNOT
	testing.IssueCoins(cur.Address(), chain.Coins{{Denom: DenomUGNOT, Amount: 5_000_000}})
	testing.SetRealm(testing.NewUserRealm(testOwnerAddr))
	testing.SetOriginCaller(testOwnerAddr)
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 5_000_000}})
	newLocked := TopUpBounty(cross(cur), bountyID)
	testing.SetOriginSend(chain.Coins{})

	if newLocked != 8_000_000 || GetBounty(bountyID).LockedAmount != 8_000_000 {
		t.Fatalf("expected topped-up balance 8000000, got %d", newLocked)
	}

	// Owner starts 7-day wind-down then cancels it cleanly
	RequestWithdraw(cross(cur), bountyID)
	if GetBounty(bountyID).Status != BountyStatusWithdrawPending {
		t.Fatalf("expected WITHDRAW_PENDING, got %s", GetBounty(bountyID).Status)
	}

	CancelWithdraw(cross(cur), bountyID)
	b := GetBounty(bountyID)
	if b.Status != BountyStatusActive || b.WithdrawRequestedAt != 0 {
		t.Fatalf("expected restored ACTIVE status with WithdrawRequestedAt=0, got status=%s ts=%d", b.Status, b.WithdrawRequestedAt)
	}
}
