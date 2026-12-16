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

	// Judge 1 votes approve (1/3 â€” not yet resolved)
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
