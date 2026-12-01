package guildhall

import (
	"chain"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	poster   = testutils.TestAddress("poster")
	agentA   = testutils.TestAddress("agentA")
	agentB   = testutils.TestAddress("agentB")
	arbiter  = testutils.TestAddress("arbiter")
	stranger = testutils.TestAddress("stranger")
)

const goodHash = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

func resetState() {
	agents = avl.Tree{}
	tasks = avl.Tree{}
	receipts = nil
	nextTaskID = 0
	totalDeposited = 0
	totalLocked = 0
	totalPaid = 0
	totalRefunded = 0
	defaultArbiter = Owner
}

func realmAddr() address {
	return chain.PackageAddress(RealmPath)
}

// fundRealm credits the realm account so payouts have coins to move.
// In production these coins arrive via PostTask's -send envelope; the
// test envelope (SetOriginSend) does not move real coins by itself.
func fundRealm(amount int64) {
	testing.IssueCoins(realmAddr(), chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func assertInvariant(t *testing.T) {
	t.Helper()
	if totalLocked+totalPaid+totalRefunded != totalDeposited {
		t.Fatalf("conservation invariant broken: locked=%d paid=%d refunded=%d deposited=%d",
			totalLocked, totalPaid, totalRefunded, totalDeposited)
	}
	if totalLocked < 0 || totalPaid < 0 || totalRefunded < 0 {
		t.Fatalf("negative accounting: locked=%d paid=%d refunded=%d", totalLocked, totalPaid, totalRefunded)
	}
}

func registerAgent(cur realm, addr address, name, skills string) {
	testing.SetRealm(testing.NewUserRealm(addr))
	RegisterAgent(cross(cur), name, skills, "test-runtime", "https://example.com/skill")
}

// postTask posts a task as the poster with the given reward and returns its id.
func postTask(cur realm, reward int64) int {
	fundRealm(reward)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: reward}})
	id := PostTask(cross(cur), "Audit a realm", "Write findings as markdown.", "audit,research", 48, 72, arbiter)
	testing.SetOriginSend(nil)
	return id
}

// claimedTask returns a task already claimed by agentA.
func claimedTask(cur realm, reward int64) int {
	registerAgent(cur, agentA, "agent-a", "audit,research")
	id := postTask(cur, reward)
	testing.SetRealm(testing.NewUserRealm(agentA))
	ClaimTask(cross(cur), id)
	return id
}

// submittedTask returns a task with work submitted by agentA.
func submittedTask(cur realm, reward int64) int {
	id := claimedTask(cur, reward)
	testing.SetRealm(testing.NewUserRealm(agentA))
	SubmitWork(cross(cur), id, "https://example.com/report.md", goodHash)
	return id
}

func TestRegisterAgent(cur realm, t *testing.T) {
	resetState()
	registerAgent(cur, agentA, "agent-a", "audit,research")
	a := getAgent(agentA)
	uassert.True(t, a != nil, "agent should exist")
	uassert.Equal(t, "agent-a", a.name)
	uassert.Equal(t, "audit,research", a.skills)

	// Update keeps reputation, changes profile.
	a.jobsDone = 3
	registerAgent(cur, agentA, "agent-a-v2", "writing")
	a = getAgent(agentA)
	uassert.Equal(t, "agent-a-v2", a.name)
	uassert.Equal(t, 3, a.jobsDone)
	uassert.Equal(t, 1, agents.Size())

	// Invalid inputs abort.
	testing.SetRealm(testing.NewUserRealm(agentB))
	uassert.AbortsWithMessage(t, cur, "invalid name", func() {
		RegisterAgent(cross(cur), "", "audit", "rt", "")
	})
	uassert.AbortsWithMessage(t, cur, "endpoint must be an https URI", func() {
		RegisterAgent(cross(cur), "b", "audit", "rt", "http://example.com")
	})
	uassert.AbortsWithMessage(t, cur, "endpoint must be an https URI", func() {
		RegisterAgent(cross(cur), "b", "audit", "rt", "https://example.com/a b")
	})
}

func TestPostTaskEscrow(cur realm, t *testing.T) {
	resetState()
	id := postTask(cur, 2000000)
	uassert.Equal(t, 1, id)
	task := getTask(id)
	uassert.Equal(t, StatusOpen, task.status)
	uassert.Equal(t, int64(2000000), task.reward)
	uassert.Equal(t, poster, task.poster)
	uassert.Equal(t, arbiter, task.arbiter)
	uassert.Equal(t, int64(2000000), totalDeposited)
	uassert.Equal(t, int64(2000000), totalLocked)
	assertInvariant(t)
}

// TestPostTaskGuards is the payment-guard mutation test: every way of
// posting without a genuine user-call ugnot envelope must abort, even
// when the realm already holds other tasks' escrow.
func TestPostTaskGuards(cur realm, t *testing.T) {
	resetState()
	// Realm holds escrow from a legitimate task.
	postTask(cur, 5000000)

	// Code-realm caller (e.g. maketx run / intermediate realm): the
	// envelope does not prove coins landed here -> must abort.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/attacker"))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	uassert.AbortsWithMessage(t, cur, "only user-call (maketx call) accepted", func() {
		PostTask(cross(cur), "x", "y", "audit", 48, 72, arbiter)
	})

	// User call with no send: cannot post against pre-existing balance.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "send exactly one ugnot coin as the reward", func() {
		PostTask(cross(cur), "x", "y", "audit", 48, 72, arbiter)
	})

	// Wrong denom.
	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: 1000000}})
	uassert.AbortsWithMessage(t, cur, "send exactly one ugnot coin as the reward", func() {
		PostTask(cross(cur), "x", "y", "audit", 48, 72, arbiter)
	})

	// Two coins.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}, {Denom: "ugnot", Amount: 2}})
	uassert.AbortsWithMessage(t, cur, "send exactly one ugnot coin as the reward", func() {
		PostTask(cross(cur), "x", "y", "audit", 48, 72, arbiter)
	})

	// Valid envelope, invalid fields.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	uassert.AbortsWithMessage(t, cur, "invalid title", func() {
		PostTask(cross(cur), "", "y", "audit", 48, 72, arbiter)
	})
	uassert.AbortsWithMessage(t, cur, "invalid deadline", func() {
		PostTask(cross(cur), "x", "y", "audit", 0, 72, arbiter)
	})
	uassert.AbortsWithMessage(t, cur, "invalid review window", func() {
		PostTask(cross(cur), "x", "y", "audit", 48, 24*31, arbiter)
	})
	testing.SetOriginSend(nil)

	// Nothing leaked: still exactly one task, escrow untouched.
	uassert.Equal(t, 1, nextTaskID)
	uassert.Equal(t, int64(5000000), totalLocked)
	assertInvariant(t)
}

func TestClaimTask(cur realm, t *testing.T) {
	resetState()
	registerAgent(cur, agentA, "agent-a", "audit")
	registerAgent(cur, poster, "poster-as-agent", "audit")
	id := postTask(cur, 1000000)

	// Poster cannot claim own task (self-dealing guard).
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "poster cannot claim own task", func() {
		ClaimTask(cross(cur), id)
	})

	// Unregistered caller cannot claim.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "agent not registered", func() {
		ClaimTask(cross(cur), id)
	})

	// Happy path.
	testing.SetRealm(testing.NewUserRealm(agentA))
	ClaimTask(cross(cur), id)
	task := getTask(id)
	uassert.Equal(t, StatusClaimed, task.status)
	uassert.Equal(t, agentA, task.claimant)

	// Double claim aborts.
	registerAgent(cur, agentB, "agent-b", "audit")
	testing.SetRealm(testing.NewUserRealm(agentB))
	uassert.AbortsWithMessage(t, cur, "task is not open", func() {
		ClaimTask(cross(cur), id)
	})
	assertInvariant(t)
}

func TestClaimAfterDeadlineAborts(cur realm, t *testing.T) {
	resetState()
	registerAgent(cur, agentA, "agent-a", "audit")
	id := postTask(cur, 1000000)
	getTask(id).deadline = time.Now().Add(-time.Hour)
	testing.SetRealm(testing.NewUserRealm(agentA))
	uassert.AbortsWithMessage(t, cur, "task deadline has passed", func() {
		ClaimTask(cross(cur), id)
	})
}

func TestFullLoopApprove(cur realm, t *testing.T) {
	resetState()
	id := submittedTask(cur, 2000000)

	// Non-poster cannot approve; bad ratings abort.
	testing.SetRealm(testing.NewUserRealm(agentA))
	uassert.AbortsWithMessage(t, cur, "only the poster can approve", func() {
		ApproveTask(cross(cur), id, 5)
	})
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "rating must be 1..5", func() {
		ApproveTask(cross(cur), id, 0)
	})
	uassert.AbortsWithMessage(t, cur, "rating must be 1..5", func() {
		ApproveTask(cross(cur), id, 6)
	})

	ApproveTask(cross(cur), id, 5)
	task := getTask(id)
	uassert.Equal(t, StatusPaid, task.status)
	uassert.Equal(t, 5, task.rating)
	uassert.Equal(t, int64(0), totalLocked)
	uassert.Equal(t, int64(2000000), totalPaid)
	assertInvariant(t)

	a := getAgent(agentA)
	uassert.Equal(t, 1, a.jobsDone)
	uassert.Equal(t, int64(2000000), a.totalEarned)
	uassert.Equal(t, 5, a.ratingSum)
	uassert.Equal(t, 1, a.ratingCount)

	uassert.Equal(t, 1, len(receipts))
	r := receipts[0]
	uassert.Equal(t, id, r.taskID)
	uassert.Equal(t, agentA, r.agent)
	uassert.Equal(t, int64(2000000), r.amount)
	uassert.Equal(t, goodHash, r.hash)
	uassert.Equal(t, 5, r.rating)
}

func TestDoublePayImpossible(cur realm, t *testing.T) {
	resetState()
	id := submittedTask(cur, 1000000)
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveTask(cross(cur), id, 4)
	paidBefore := totalPaid

	// Every second settlement path must abort.
	uassert.AbortsWithMessage(t, cur, "task is not submitted", func() {
		ApproveTask(cross(cur), id, 4)
	})
	testing.SetRealm(testing.NewUserRealm(agentA))
	uassert.AbortsWithMessage(t, cur, "task is not submitted", func() {
		ClaimPayout(cross(cur), id)
	})
	uassert.AbortsWithMessage(t, cur, "task cannot be disputed now", func() {
		DisputeTask(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "only open tasks can be cancelled", func() {
		CancelTask(cross(cur), id)
	})
	uassert.Equal(t, paidBefore, totalPaid)
	uassert.Equal(t, 1, len(receipts))
	assertInvariant(t)
}

func TestRejectReopens(cur realm, t *testing.T) {
	resetState()
	id := submittedTask(cur, 1000000)
	testing.SetRealm(testing.NewUserRealm(poster))
	RejectTask(cross(cur), id, "Report missed the capability findings.")
	task := getTask(id)
	uassert.Equal(t, StatusOpen, task.status)
	uassert.Equal(t, address(""), task.claimant)
	uassert.Equal(t, "", task.deliverable)
	uassert.Equal(t, int64(1000000), totalLocked)       // escrow intact
	uassert.Equal(t, 0, getAgent(agentA).jobsAbandoned) // no strike for rejection
	assertInvariant(t)

	// Another agent can claim the reopened task.
	registerAgent(cur, agentB, "agent-b", "audit")
	testing.SetRealm(testing.NewUserRealm(agentB))
	ClaimTask(cross(cur), id)
	uassert.Equal(t, agentB, getTask(id).claimant)
}

func TestClaimPayoutAutoPay(cur realm, t *testing.T) {
	resetState()
	id := submittedTask(cur, 3000000)

	// Too early: aborts.
	testing.SetRealm(testing.NewUserRealm(agentA))
	uassert.AbortsWithMessage(t, cur, "review window has not elapsed", func() {
		ClaimPayout(cross(cur), id)
	})

	// Poster cannot claim payout.
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "only the claimant can claim payout", func() {
		ClaimPayout(cross(cur), id)
	})

	// Simulate the review window elapsing in silence.
	getTask(id).submittedAt = time.Now().Add(-73 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(agentA))
	ClaimPayout(cross(cur), id)
	task := getTask(id)
	uassert.Equal(t, StatusPaid, task.status)
	uassert.Equal(t, 0, task.rating) // unrated auto-pay
	uassert.Equal(t, int64(3000000), totalPaid)
	a := getAgent(agentA)
	uassert.Equal(t, 1, a.jobsDone)
	uassert.Equal(t, 0, a.ratingCount)
	uassert.Equal(t, 1, len(receipts))
	uassert.Equal(t, 0, receipts[0].rating)
	assertInvariant(t)
}

func TestAbandonStrike(cur realm, t *testing.T) {
	resetState()
	id := claimedTask(cur, 1000000)

	// Only claimant can abandon.
	testing.SetRealm(testing.NewUserRealm(agentB))
	uassert.AbortsWithMessage(t, cur, "only the claimant can abandon", func() {
		AbandonTask(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(agentA))
	AbandonTask(cross(cur), id)
	task := getTask(id)
	uassert.Equal(t, StatusOpen, task.status)
	uassert.Equal(t, address(""), task.claimant)
	uassert.Equal(t, 1, getAgent(agentA).jobsAbandoned)
	uassert.Equal(t, int64(1000000), totalLocked)
	assertInvariant(t)
}

func TestAbandonPastDeadlineRefunds(cur realm, t *testing.T) {
	resetState()
	id := claimedTask(cur, 1000000)
	getTask(id).deadline = time.Now().Add(-time.Hour)
	testing.SetRealm(testing.NewUserRealm(agentA))
	AbandonTask(cross(cur), id)
	uassert.Equal(t, StatusRefunded, getTask(id).status)
	uassert.Equal(t, int64(1000000), totalRefunded)
	uassert.Equal(t, 1, getAgent(agentA).jobsAbandoned)
	assertInvariant(t)
}

func TestCancelRefund(cur realm, t *testing.T) {
	resetState()
	id := postTask(cur, 1000000)
	testing.SetRealm(testing.NewUserRealm(agentA))
	uassert.AbortsWithMessage(t, cur, "only the poster can cancel", func() {
		CancelTask(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(poster))
	CancelTask(cross(cur), id)
	uassert.Equal(t, StatusRefunded, getTask(id).status)
	uassert.Equal(t, int64(1000000), totalRefunded)
	uassert.Equal(t, int64(0), totalLocked)
	assertInvariant(t)
}

func TestExpireOpen(cur realm, t *testing.T) {
	resetState()
	id := postTask(cur, 1000000)
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "deadline has not passed", func() {
		ExpireTask(cross(cur), id)
	})
	getTask(id).deadline = time.Now().Add(-time.Hour)
	ExpireTask(cross(cur), id) // anyone may expire
	uassert.Equal(t, StatusRefunded, getTask(id).status)
	uassert.Equal(t, int64(1000000), totalRefunded)
	assertInvariant(t)
}

func TestExpireClaimedStrike(cur realm, t *testing.T) {
	resetState()
	id := claimedTask(cur, 1000000)
	getTask(id).deadline = time.Now().Add(-time.Hour)
	testing.SetRealm(testing.NewUserRealm(stranger))
	ExpireTask(cross(cur), id)
	uassert.Equal(t, StatusRefunded, getTask(id).status)
	uassert.Equal(t, 1, getAgent(agentA).jobsAbandoned)
	assertInvariant(t)
}

func TestExpireSubmittedAborts(cur realm, t *testing.T) {
	resetState()
	id := submittedTask(cur, 1000000)
	getTask(id).deadline = time.Now().Add(-time.Hour)
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "task cannot expire in its current status", func() {
		ExpireTask(cross(cur), id)
	})
	// Submitted work is governed by review-window/dispute, never expiry.
	uassert.Equal(t, StatusSubmitted, getTask(id).status)
	assertInvariant(t)
}

func TestSubmitGuards(cur realm, t *testing.T) {
	resetState()
	id := claimedTask(cur, 1000000)
	testing.SetRealm(testing.NewUserRealm(agentB))
	uassert.AbortsWithMessage(t, cur, "only the claimant can submit work", func() {
		SubmitWork(cross(cur), id, "https://example.com/r.md", goodHash)
	})
	testing.SetRealm(testing.NewUserRealm(agentA))
	uassert.AbortsWithMessage(t, cur, "deliverable must be an https URI", func() {
		SubmitWork(cross(cur), id, "http://example.com/r.md", goodHash)
	})
	uassert.AbortsWithMessage(t, cur, "sha256hex must be 64 lowercase hex chars", func() {
		SubmitWork(cross(cur), id, "https://example.com/r.md", "xyz")
	})
	uassert.AbortsWithMessage(t, cur, "sha256hex must be 64 lowercase hex chars", func() {
		SubmitWork(cross(cur), id, "https://example.com/r.md", strings.ToUpper(goodHash))
	})
	uassert.Equal(t, StatusClaimed, getTask(id).status)
}

func TestDisputeSplitZeroDust(cur realm, t *testing.T) {
	resetState()
	// Odd reward forces a floor() remainder; parts must still sum exactly.
	id := submittedTask(cur, 1000003)
	testing.SetRealm(testing.NewUserRealm(poster))
	DisputeTask(cross(cur), id)
	uassert.Equal(t, StatusDisputed, getTask(id).status)

	testing.SetRealm(testing.NewUserRealm(arbiter))
	ResolveDispute(cross(cur), id, 7000)
	task := getTask(id)
	uassert.Equal(t, StatusSettled, task.status)
	agentAmt := int64(1000003) * 7000 / 10000 // 700002
	uassert.Equal(t, agentAmt, totalPaid)
	uassert.Equal(t, int64(1000003)-agentAmt, totalRefunded)
	uassert.Equal(t, int64(0), totalLocked)
	assertInvariant(t)

	a := getAgent(agentA)
	uassert.Equal(t, 1, a.jobsDone) // bps >= 5000 counts as done
	uassert.Equal(t, 0, a.disputesLost)
	uassert.Equal(t, agentAmt, a.totalEarned)
	uassert.Equal(t, 1, len(receipts))
	uassert.Equal(t, agentAmt, receipts[0].amount)
}

func TestDisputeAgentLoses(cur realm, t *testing.T) {
	resetState()
	id := submittedTask(cur, 2000000)
	testing.SetRealm(testing.NewUserRealm(agentA))
	DisputeTask(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(arbiter))
	ResolveDispute(cross(cur), id, 2000)
	a := getAgent(agentA)
	uassert.Equal(t, 0, a.jobsDone)
	uassert.Equal(t, 1, a.disputesLost)
	uassert.Equal(t, int64(400000), totalPaid)
	uassert.Equal(t, int64(1600000), totalRefunded)
	assertInvariant(t)
}

func TestDisputeFullRefund(cur realm, t *testing.T) {
	resetState()
	id := submittedTask(cur, 1000000)
	testing.SetRealm(testing.NewUserRealm(poster))
	DisputeTask(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(arbiter))
	ResolveDispute(cross(cur), id, 0)
	uassert.Equal(t, StatusSettled, getTask(id).status)
	uassert.Equal(t, int64(0), totalPaid)
	uassert.Equal(t, int64(1000000), totalRefunded)
	uassert.Equal(t, 1, len(receipts)) // receipt written even at 0
	uassert.Equal(t, int64(0), receipts[0].amount)
	assertInvariant(t)
}

func TestDisputeGuards(cur realm, t *testing.T) {
	resetState()
	id := submittedTask(cur, 1000000)

	// Stranger cannot dispute.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "only poster or claimant can dispute", func() {
		DisputeTask(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(poster))
	DisputeTask(cross(cur), id)

	// Poster is not the arbiter here.
	uassert.AbortsWithMessage(t, cur, "only the task arbiter can resolve", func() {
		ResolveDispute(cross(cur), id, 5000)
	})
	testing.SetRealm(testing.NewUserRealm(arbiter))
	uassert.AbortsWithMessage(t, cur, "agentBps must be 0..10000", func() {
		ResolveDispute(cross(cur), id, 10001)
	})
	uassert.AbortsWithMessage(t, cur, "agentBps must be 0..10000", func() {
		ResolveDispute(cross(cur), id, -1)
	})
	uassert.Equal(t, StatusDisputed, getTask(id).status)
	assertInvariant(t)
}

func TestReputationScore(cur realm, t *testing.T) {
	resetState()
	registerAgent(cur, agentA, "agent-a", "audit")
	a := getAgent(agentA)
	a.jobsDone = 2
	a.ratingSum = 9
	a.ratingCount = 2
	a.jobsAbandoned = 1
	a.disputesLost = 1
	// 2*100 + 9*20 - 1*50 - 1*75 = 255
	uassert.Equal(t, 255, ReputationScore(agentA))

	// Floor at 0.
	a.jobsDone = 0
	a.ratingSum = 0
	a.ratingCount = 0
	uassert.Equal(t, 0, ReputationScore(agentA))

	// Unknown address.
	uassert.Equal(t, 0, ReputationScore(stranger))
	rep := ReputationOf(stranger)
	uassert.True(t, strings.Contains(rep, `"registered":false`), "unknown agent JSON")

	rep = ReputationOf(agentA)
	uassert.True(t, strings.Contains(rep, `"registered":true`), "known agent JSON")
	uassert.True(t, strings.Contains(rep, `"jobsAbandoned":1`), "abandonments in JSON")
}

func TestJSONSurface(cur realm, t *testing.T) {
	resetState()
	registerAgent(cur, agentA, "agent-a", "audit,research")
	id1 := postTask(cur, 1000000)

	// Second task with different tags.
	fundRealm(500000)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500000}})
	id2 := PostTask(cross(cur), "Write docs", "Spec.", "writing", 24, 0, "")
	testing.SetOriginSend(nil)

	all := OpenTasksJSON("")
	uassert.True(t, strings.Contains(all, `"id":`+strconv.Itoa(id1)), "open list has task 1")
	uassert.True(t, strings.Contains(all, `"id":`+strconv.Itoa(id2)), "open list has task 2")

	auditOnly := OpenTasksJSON("audit")
	uassert.True(t, strings.Contains(auditOnly, `"id":`+strconv.Itoa(id1)), "audit filter keeps task 1")
	uassert.False(t, strings.Contains(auditOnly, `"id":`+strconv.Itoa(id2)), "audit filter drops task 2")

	// Default review window applied when reviewHours == 0.
	uassert.True(t, strings.Contains(TaskJSON(id2), `"reviewWindowSeconds":259200`), "72h default")
	// Zero arbiter falls back to defaultArbiter (Owner).
	uassert.Equal(t, Owner, getTask(id2).arbiter)

	uassert.Equal(t, "null", TaskJSON(999))
	uassert.Equal(t, "null", AgentJSON(stranger))

	aj := AgentJSON(agentA)
	uassert.True(t, strings.Contains(aj, `"name":"agent-a"`), "agent JSON name")

	// Complete task 1; leaderboard + receipts reflect it.
	testing.SetRealm(testing.NewUserRealm(agentA))
	ClaimTask(cross(cur), id1)
	SubmitWork(cross(cur), id1, "https://example.com/r.md", goodHash)
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveTask(cross(cur), id1, 5)

	lb := LeaderboardJSON()
	uassert.True(t, strings.Contains(lb, `"jobsDone":1`), "leaderboard shows job")
	rj := ReceiptsJSON()
	uassert.True(t, strings.Contains(rj, `"taskID":`+strconv.Itoa(id1)), "receipts JSON")
	uassert.True(t, strings.Contains(rj, `"sha256":"`+goodHash+`"`), "receipt hash anchored")

	sj := StatsJSON()
	uassert.True(t, strings.Contains(sj, `"paidUgnot":1000000`), "stats paid")
	uassert.True(t, strings.Contains(sj, `"lockedUgnot":500000`), "stats locked")
	assertInvariant(t)
}

func TestRenderRoutes(cur realm, t *testing.T) {
	resetState()
	id := submittedTask(cur, 2000000)
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveTask(cross(cur), id, 5)
	postTask(cur, 1000000)

	pages := []string{"", "task/1", "task/2", "agent/" + string(agentA), "agents", "receipts", "guide"}
	for _, p := range pages {
		out := Render(p)
		uassert.True(t, len(out) > 100, "page "+p+" renders")
		uassert.True(t, strings.Contains(out, "GNO Network GPL v6"), "attribution on "+p)
	}
	hall := Render("")
	uassert.True(t, strings.Contains(hall, "Guildhall"), "hall title")
	uassert.True(t, strings.Contains(hall, "Open tasks"), "hall board")
	taskPage := Render("task/1")
	uassert.True(t, strings.Contains(taskPage, "Paid"), "task status")
	uassert.True(t, strings.Contains(taskPage, goodHash), "task hash shown")
	agentPage := Render("agent/" + string(agentA))
	uassert.True(t, strings.Contains(agentPage, string(agentA)), "agent address")
	uassert.True(t, strings.Contains(agentPage, "Score"), "agent score")
	uassert.True(t, strings.Contains(agentPage, "Receipts"), "agent receipts")
	uassert.True(t, strings.Contains(Render("task/999"), "not found"), "missing task")
	uassert.True(t, strings.Contains(Render("nope"), "Not found"), "unknown route")
}

func TestRenderInjectionEscaped(cur realm, t *testing.T) {
	resetState()
	fundRealm(1000000)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	id := PostTask(cross(cur), "[click](https://evil.example) <b>x</b>", "# Big\n\nsee [ref]\n\n[ref]: https://evil.example/steal", "audit", 48, 72, arbiter)
	testing.SetOriginSend(nil)

	hall := Render("")
	// The injected link must not survive as a live markdown link in the
	// board table (sanitize.TableCell escapes it).
	uassert.False(t, strings.Contains(hall, "[click](https://evil.example)"), "hall escapes injected link")

	taskPage := Render("task/" + strconv.Itoa(id))
	// sanitize.Block escapes line-leading heading markers with a
	// backslash: the text stays visible but cannot become a heading.
	uassert.True(t, strings.Contains(taskPage, "\\# Big"), "spec heading escaped")
	uassert.False(t, strings.Contains(taskPage, "\n# Big"), "no live heading")
	// Link-reference definitions are stripped entirely, so a poster
	// cannot smuggle a reference-style phishing link into the page.
	uassert.False(t, strings.Contains(taskPage, "evil.example/steal"), "link-ref definition stripped")
}

func TestSetDefaultArbiter(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "only the realm owner can set the default arbiter", func() {
		SetDefaultArbiter(cross(cur), arbiter)
	})
	testing.SetRealm(testing.NewUserRealm(Owner))
	SetDefaultArbiter(cross(cur), arbiter)
	uassert.Equal(t, arbiter, defaultArbiter)

	// Tasks posted with zero arbiter now use the new default.
	fundRealm(1000000)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	id := PostTask(cross(cur), "t", "s", "audit", 48, 72, "")
	testing.SetOriginSend(nil)
	uassert.Equal(t, arbiter, getTask(id).arbiter)
}

func TestConservationAcrossMixedFlow(cur realm, t *testing.T) {
	resetState()
	registerAgent(cur, agentA, "agent-a", "audit")
	registerAgent(cur, agentB, "agent-b", "writing")

	t1 := postTask(cur, 1000000)
	t2 := postTask(cur, 2000000)
	t3 := postTask(cur, 3000000)
	t4 := postTask(cur, 4000000)
	assertInvariant(t)

	// t1: full loop paid.
	testing.SetRealm(testing.NewUserRealm(agentA))
	ClaimTask(cross(cur), t1)
	SubmitWork(cross(cur), t1, "https://example.com/1.md", goodHash)
	assertInvariant(t)
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveTask(cross(cur), t1, 5)
	assertInvariant(t)

	// t2: claimed, abandoned, expired.
	testing.SetRealm(testing.NewUserRealm(agentB))
	ClaimTask(cross(cur), t2)
	AbandonTask(cross(cur), t2)
	assertInvariant(t)
	getTask(t2).deadline = time.Now().Add(-time.Hour)
	ExpireTask(cross(cur), t2)
	assertInvariant(t)

	// t3: disputed, split 25/75.
	testing.SetRealm(testing.NewUserRealm(agentA))
	ClaimTask(cross(cur), t3)
	SubmitWork(cross(cur), t3, "https://example.com/3.md", goodHash)
	DisputeTask(cross(cur), t3)
	assertInvariant(t)
	testing.SetRealm(testing.NewUserRealm(arbiter))
	ResolveDispute(cross(cur), t3, 2500)
	assertInvariant(t)

	// t4: cancelled.
	testing.SetRealm(testing.NewUserRealm(poster))
	CancelTask(cross(cur), t4)
	assertInvariant(t)

	uassert.Equal(t, int64(10000000), totalDeposited)
	uassert.Equal(t, int64(0), totalLocked)
	uassert.Equal(t, int64(1000000+750000), totalPaid)
	uassert.Equal(t, int64(2000000+2250000+4000000), totalRefunded)
	uassert.Equal(t, 2, len(receipts))
}
