package agentescrow

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	payer    = testutils.TestAddress("payer")
	agent    = testutils.TestAddress("agent")
	arbiter  = testutils.TestAddress("arbiter")
	stranger = testutils.TestAddress("stranger")
)

// --- helpers ---

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

func h(offset int64) string {
	return strconv.FormatInt(runtime.ChainHeight()+offset, 10)
}

// user returns a user realm. testing.SetRealm must be called directly in
// the test function: it overrides the realm of the calling frame only.
func user(addr address) runtime.Realm {
	return testing.NewUserRealm(addr)
}

// fund gives the realm enough coins to pay out: in unit tests
// SetOriginSend only sets the envelope, it does not move coins.
func fund(total int64) {
	testing.IssueCoins(realmAddr, chain.Coins{{Denom, total}})
}

// newTask creates a task sending exactly total ugnot. The caller must
// first run testing.SetRealm(user(payer)).
func newTask(total int64, amounts, deadlines string, rlm realm) int {
	fund(total)
	testing.SetOriginSend(chain.Coins{{Denom, total}})
	id := CreateTask(cross(rlm), agent, arbiter, "Summarize 200 support tickets",
		"Agent produces a weekly digest", amounts, deadlines)
	testing.SetOriginSend(nil)
	return id
}

// deliver submits a deliverable. The caller must first run
// testing.SetRealm(user(agent)).
func deliver(id, ms int, rlm realm) {
	Deliver(cross(rlm), id, ms, "sha256:9f86d081884c7d65", "https://example.com/report.md")
}

// --- creation ---

func TestCreateTask(cur realm, t *testing.T) {
	lockedBefore, _, _, heldBefore, countBefore := Stats()

	testing.SetRealm(user(payer))
	id := newTask(3_000_000, "1000000,2000000", h(10)+","+h(20), cur)

	uassert.Equal(t, countBefore+1, id)
	uassert.Equal(t, countBefore+1, TaskCount())
	locked, _, _, held, _ := Stats()
	uassert.Equal(t, lockedBefore+3_000_000, locked)
	uassert.Equal(t, heldBefore+3_000_000, held)

	task := tasks[id-1]
	uassert.Equal(t, payer, task.Payer)
	uassert.Equal(t, agent, task.Agent)
	uassert.Equal(t, arbiter, task.Arbiter)
	uassert.Equal(t, int64(3_000_000), task.Total)
	uassert.Equal(t, 2, len(task.Milestones))
	uassert.Equal(t, "pending", MilestoneState(id, 1))
	uassert.Equal(t, "pending", MilestoneState(id, 2))
}

func TestCreateTask_AmountMustMatchSent(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	testing.SetOriginSend(chain.Coins{{Denom, 2_500_000}})
	defer testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "must equal the sum of milestone amounts", func() {
		CreateTask(cross(cur), agent, arbiter, "t", "", "1000000,2000000", h(10)+","+h(20))
	})
	testing.SetOriginSend(chain.Coins{{"uatom", 3_000_000}})
	uassert.AbortsContains(t, cur, "send exactly one coin type", func() {
		CreateTask(cross(cur), agent, arbiter, "t", "", "1000000,2000000", h(10)+","+h(20))
	})
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "send exactly one coin type", func() {
		CreateTask(cross(cur), agent, arbiter, "t", "", "1000000", h(10))
	})
}

func TestCreateTask_ParameterValidation(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	testing.SetOriginSend(chain.Coins{{Denom, 6000}})
	defer testing.SetOriginSend(nil)

	cases := []struct {
		name, want                string
		ag, ar                    address
		title, amounts, deadlines string
	}{
		{"no milestones", "1 to 5 milestones", agent, arbiter, "t", "", ""},
		{"six milestones", "1 to 5 milestones", agent, arbiter, "t", "1000,1000,1000,1000,1000,1000",
			strings.Repeat(h(10)+",", 5) + h(10)},
		{"length mismatch", "same number of entries", agent, arbiter, "t", "3000,3000", h(10)},
		{"deadline in past", "above the current block height", agent, arbiter, "t", "6000", h(0)},
		{"decreasing deadlines", "must not decrease", agent, arbiter, "t", "3000,3000", h(20) + "," + h(10)},
		{"tiny milestone", "at least 1000ugnot", agent, arbiter, "t", "5500,500", h(10) + "," + h(20)},
		{"negative amount", "at least 1000ugnot", agent, arbiter, "t", "7000,-1000", h(10) + "," + h(20)},
		{"not a number", "invalid number in amounts", agent, arbiter, "t", "6k", h(10)},
		{"empty title", "title is required", agent, arbiter, "  ", "6000", h(10)},
		{"agent is payer", "three different addresses", payer, arbiter, "t", "6000", h(10)},
		{"agent is arbiter", "three different addresses", agent, agent, "t", "6000", h(10)},
		{"invalid agent", "invalid agent address", address("g1notanaddress"), arbiter, "t", "6000", h(10)},
	}
	for _, c := range cases {
		uassert.AbortsContains(t, cur, c.want, func() {
			CreateTask(cross(cur), c.ag, c.ar, c.title, "", c.amounts, c.deadlines)
		}, c.name)
	}
}

// --- delivery and approval ---

func TestDeliverAndApprove(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	id := newTask(3_000_000, "1000000,2000000", h(10)+","+h(20), cur)
	_, releasedBefore, _, _, _ := Stats()
	agentBefore := balance(agent)

	testing.SetRealm(user(agent))
	deliver(id, 1, cur)
	uassert.Equal(t, "delivered", MilestoneState(id, 1))
	m := tasks[id-1].Milestones[0]
	uassert.Equal(t, "sha256:9f86d081884c7d65", m.DeliverableHash)
	uassert.Equal(t, runtime.ChainHeight(), m.DeliveredAt)

	testing.SetRealm(user(payer))
	Approve(cross(cur), id, 1)
	uassert.Equal(t, "released", MilestoneState(id, 1))
	uassert.Equal(t, agentBefore+1_000_000, balance(agent))
	_, released, _, _, _ := Stats()
	uassert.Equal(t, releasedBefore+1_000_000, released)
	uassert.False(t, tasks[id-1].IsClosed())
}

func TestDeliver_Validation(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	id := newTask(1_000_000, "1000000", h(5), cur)

	testing.SetRealm(user(payer))
	uassert.AbortsContains(t, cur, "only the agent can deliver", func() {
		Deliver(cross(cur), id, 1, "abc", "")
	})
	testing.SetRealm(user(agent))
	uassert.AbortsContains(t, cur, "invalid deliverable hash", func() {
		Deliver(cross(cur), id, 1, "", "")
	})
	uassert.AbortsContains(t, cur, "invalid deliverable hash", func() {
		Deliver(cross(cur), id, 1, "has space", "")
	})
	uassert.AbortsContains(t, cur, "invalid proof link", func() {
		Deliver(cross(cur), id, 1, "abc", "javascript:alert(1)")
	})
	uassert.AbortsContains(t, cur, "milestone not found", func() {
		Deliver(cross(cur), id, 2, "abc", "")
	})
	uassert.AbortsContains(t, cur, "task not found", func() {
		Deliver(cross(cur), 9999, 1, "abc", "")
	})

	testing.SkipHeights(6)
	uassert.AbortsContains(t, cur, "delivery deadline has passed", func() {
		Deliver(cross(cur), id, 1, "abc", "")
	})
}

func TestApprove_PermissionsAndNoDoublePay(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	id := newTask(1_000_000, "1000000", h(10), cur)

	testing.SetRealm(user(payer))
	uassert.AbortsContains(t, cur, "not awaiting approval", func() {
		Approve(cross(cur), id, 1)
	})

	testing.SetRealm(user(agent))
	deliver(id, 1, cur)
	testing.SetRealm(user(agent))
	uassert.AbortsContains(t, cur, "only the payer can approve", func() {
		Approve(cross(cur), id, 1)
	})
	testing.SetRealm(user(stranger))
	uassert.AbortsContains(t, cur, "only the payer can approve", func() {
		Approve(cross(cur), id, 1)
	})

	testing.SetRealm(user(payer))
	Approve(cross(cur), id, 1)
	agentAfter := balance(agent)
	uassert.AbortsContains(t, cur, "not awaiting approval (status: released)", func() {
		Approve(cross(cur), id, 1)
	})
	uassert.Equal(t, agentAfter, balance(agent))
}

// --- refunds ---

func TestRefundExpired(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	id := newTask(3_000_000, "1000000,2000000", h(5)+","+h(50), cur)
	_, _, refundedBefore, _, _ := Stats()
	payerBefore := balance(payer)

	testing.SetRealm(user(payer))
	uassert.AbortsContains(t, cur, "deadline not reached yet", func() {
		RefundExpired(cross(cur), id, 1)
	})

	testing.SkipHeights(6)
	testing.SetRealm(user(stranger))
	uassert.AbortsContains(t, cur, "only the payer can claim a refund", func() {
		RefundExpired(cross(cur), id, 1)
	})
	testing.SetRealm(user(payer))
	RefundExpired(cross(cur), id, 1)
	uassert.Equal(t, "refunded", MilestoneState(id, 1))
	uassert.Equal(t, payerBefore+1_000_000, balance(payer))
	_, _, refunded, _, _ := Stats()
	uassert.Equal(t, refundedBefore+1_000_000, refunded)

	// no double refund, and the agent can no longer deliver it
	uassert.AbortsContains(t, cur, "only undelivered milestones can be refunded", func() {
		RefundExpired(cross(cur), id, 1)
	})
	uassert.Equal(t, payerBefore+1_000_000, balance(payer))
	testing.SetRealm(user(agent))
	uassert.AbortsContains(t, cur, "milestone is not pending", func() {
		Deliver(cross(cur), id, 1, "late", "")
	})

	// milestone 2 is still open
	testing.SetRealm(user(payer))
	uassert.AbortsContains(t, cur, "deadline not reached yet", func() {
		RefundExpired(cross(cur), id, 2)
	})
}

func TestRefund_NotForDeliveredMilestone(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	id := newTask(1_000_000, "1000000", h(5), cur)
	testing.SetRealm(user(agent))
	deliver(id, 1, cur)
	testing.SkipHeights(10) // deadline passed, but the agent delivered in time
	testing.SetRealm(user(payer))
	uassert.AbortsContains(t, cur, "only undelivered milestones can be refunded (status: delivered)", func() {
		RefundExpired(cross(cur), id, 1)
	})
}

// --- disputes ---

func TestDisputeAndResolveSplit(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	id := newTask(2_000_000, "2000000", h(10), cur)
	testing.SetRealm(user(agent))
	deliver(id, 1, cur)
	agentBefore, payerBefore := balance(agent), balance(payer)

	testing.SetRealm(user(payer))
	Dispute(cross(cur), id, 1, "Report misses half of the tickets")
	uassert.Equal(t, "disputed", MilestoneState(id, 1))
	uassert.AbortsContains(t, cur, "not awaiting approval (status: disputed)", func() {
		Approve(cross(cur), id, 1)
	})

	testing.SetRealm(user(payer))
	uassert.AbortsContains(t, cur, "only the arbiter can resolve", func() {
		Resolve(cross(cur), id, 1, 100)
	})
	testing.SetRealm(user(agent))
	uassert.AbortsContains(t, cur, "only the arbiter can resolve", func() {
		Resolve(cross(cur), id, 1, 100)
	})
	testing.SetRealm(user(arbiter))
	uassert.AbortsContains(t, cur, "between 0 and 100", func() {
		Resolve(cross(cur), id, 1, 101)
	})
	uassert.AbortsContains(t, cur, "between 0 and 100", func() {
		Resolve(cross(cur), id, 1, -1)
	})

	Resolve(cross(cur), id, 1, 70)
	uassert.Equal(t, "resolved", MilestoneState(id, 1))
	uassert.Equal(t, agentBefore+1_400_000, balance(agent))
	uassert.Equal(t, payerBefore+600_000, balance(payer))

	uassert.AbortsContains(t, cur, "milestone is not disputed", func() {
		Resolve(cross(cur), id, 1, 0)
	})
	uassert.True(t, tasks[id-1].IsClosed())
}

func TestDispute_ByAgentAndRounding(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	id := newTask(1001, "1001", h(10), cur)
	testing.SetRealm(user(agent))
	deliver(id, 1, cur)
	agentBefore, payerBefore := balance(agent), balance(payer)

	testing.SetRealm(user(agent))
	Dispute(cross(cur), id, 1, "")
	uassert.Equal(t, agent, tasks[id-1].Milestones[0].DisputedBy)

	testing.SetRealm(user(arbiter))
	Resolve(cross(cur), id, 1, 33)
	// 1001 * 33 / 100 = 330 (rounded down), payer gets the remainder 671
	uassert.Equal(t, agentBefore+330, balance(agent))
	uassert.Equal(t, payerBefore+671, balance(payer))
}

func TestDispute_Permissions(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	id := newTask(2_000_000, "1000000,1000000", h(10)+","+h(10), cur)

	testing.SetRealm(user(payer))
	uassert.AbortsContains(t, cur, "only delivered, unapproved milestones", func() {
		Dispute(cross(cur), id, 1, "")
	})
	testing.SetRealm(user(agent))
	deliver(id, 1, cur)
	testing.SetRealm(user(stranger))
	uassert.AbortsContains(t, cur, "only the payer or the agent", func() {
		Dispute(cross(cur), id, 1, "")
	})
	testing.SetRealm(user(arbiter))
	uassert.AbortsContains(t, cur, "only the payer or the agent", func() {
		Dispute(cross(cur), id, 1, "")
	})
	testing.SetRealm(user(payer))
	uassert.AbortsContains(t, cur, "dispute note too long", func() {
		Dispute(cross(cur), id, 1, strings.Repeat("x", 300))
	})

	// payer loses the right to dispute once the review window is over
	testing.SetRealm(user(agent))
	deliver(id, 2, cur)
	testing.SkipHeights(ReviewWindow + 1)
	testing.SetRealm(user(payer))
	uassert.AbortsContains(t, cur, "review window is over", func() {
		Dispute(cross(cur), id, 2, "")
	})
}

// --- auto-release ---

func TestClaimAutoRelease(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	id := newTask(1_500_000, "1500000", h(10), cur)
	testing.SetRealm(user(agent))
	deliver(id, 1, cur)
	agentBefore := balance(agent)

	testing.SetRealm(user(agent))
	uassert.AbortsContains(t, cur, "review window still open", func() {
		ClaimAutoRelease(cross(cur), id, 1)
	})
	testing.SkipHeights(ReviewWindow)
	uassert.AbortsContains(t, cur, "review window still open", func() {
		ClaimAutoRelease(cross(cur), id, 1)
	})
	testing.SkipHeights(1)
	testing.SetRealm(user(payer))
	uassert.AbortsContains(t, cur, "only the agent can claim", func() {
		ClaimAutoRelease(cross(cur), id, 1)
	})

	testing.SetRealm(user(agent))
	ClaimAutoRelease(cross(cur), id, 1)
	uassert.Equal(t, "released", MilestoneState(id, 1))
	uassert.True(t, tasks[id-1].Milestones[0].AutoReleased)
	uassert.Equal(t, agentBefore+1_500_000, balance(agent))

	// no second payout through any path
	uassert.AbortsContains(t, cur, "not awaiting approval", func() {
		ClaimAutoRelease(cross(cur), id, 1)
	})
	testing.SetRealm(user(payer))
	uassert.AbortsContains(t, cur, "not awaiting approval", func() {
		Approve(cross(cur), id, 1)
	})
	uassert.Equal(t, agentBefore+1_500_000, balance(agent))
}

func TestClaimAutoRelease_BlockedByDispute(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	id := newTask(1_000_000, "1000000", h(10), cur)
	testing.SetRealm(user(agent))
	deliver(id, 1, cur)
	testing.SetRealm(user(payer))
	Dispute(cross(cur), id, 1, "wrong format")
	testing.SkipHeights(ReviewWindow + 5)
	testing.SetRealm(user(agent))
	uassert.AbortsContains(t, cur, "not awaiting approval (status: disputed)", func() {
		ClaimAutoRelease(cross(cur), id, 1)
	})
}

// --- terminal state and accounting ---

func TestClosedTaskIsFrozen(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	id := newTask(2_000_000, "1000000,1000000", h(5)+","+h(5), cur)
	testing.SetRealm(user(agent))
	deliver(id, 1, cur)
	testing.SetRealm(user(payer))
	Approve(cross(cur), id, 1)
	testing.SkipHeights(6)
	RefundExpired(cross(cur), id, 2)
	uassert.True(t, tasks[id-1].IsClosed())

	testing.SetRealm(user(payer))
	uassert.AbortsContains(t, cur, "status: released", func() { Approve(cross(cur), id, 1) })
	uassert.AbortsContains(t, cur, "status: refunded", func() { RefundExpired(cross(cur), id, 2) })
	uassert.AbortsContains(t, cur, "status: released", func() { Dispute(cross(cur), id, 1, "") })
	testing.SetRealm(user(agent))
	uassert.AbortsContains(t, cur, "status: refunded", func() { Deliver(cross(cur), id, 2, "x", "") })
	uassert.AbortsContains(t, cur, "status: released", func() { ClaimAutoRelease(cross(cur), id, 1) })
	testing.SetRealm(user(arbiter))
	uassert.AbortsContains(t, cur, "status: released", func() { Resolve(cross(cur), id, 1, 50) })

	uassert.True(t, strings.Contains(Render("task/"+strconv.Itoa(id)), "**State:** closed"))
}

func TestStatsBalanceWithRealmHoldings(cur realm, t *testing.T) {
	locked, released, refunded, held, _ := Stats()
	uassert.Equal(t, locked-released-refunded, held)
	uassert.True(t, held >= 0)
}

// --- render ---

func TestRender(cur realm, t *testing.T) {
	testing.SetRealm(user(payer))
	id := newTask(2_000_000, "500000,1500000", h(10)+","+h(20), cur)
	testing.SetRealm(user(agent))
	deliver(id, 1, cur)

	home := Render("")
	uassert.True(t, strings.Contains(home, "# AgentEscrow"))
	uassert.True(t, strings.Contains(home, "## Totals"))
	uassert.True(t, strings.Contains(home, "Summarize 200 support tickets"))
	uassert.True(t, strings.Contains(home, "/r/dev/agentescrow:task/"+strconv.Itoa(id)) ||
		strings.Contains(home, ":task/"+strconv.Itoa(id)))

	page := Render("task/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(page, "# Task #"+strconv.Itoa(id)))
	uassert.True(t, strings.Contains(page, "`sha256:9f86d081884c7d65`"))
	uassert.True(t, strings.Contains(page, "| 1 | 0.5 GNOT | 25.0% |"))
	uassert.True(t, strings.Contains(page, "| 2 | 1.5 GNOT | 75.0% |"))
	uassert.True(t, strings.Contains(page, "delivered"))
	uassert.True(t, strings.Contains(page, "`"+agent.String()+"`"))

	uassert.True(t, strings.Contains(Render("task/99999"), "Task not found"))
	uassert.True(t, strings.Contains(Render("nope"), "404"))
}

func TestRender_EscapesUserText(cur realm, t *testing.T) {
	fund(1000)
	testing.SetRealm(user(payer))
	testing.SetOriginSend(chain.Coins{{Denom, 1000}})
	id := CreateTask(cross(cur), agent, arbiter, "Evil | [x](javascript:alert(1))", "line1\nline2 <b>", "1000", h(10))
	testing.SetOriginSend(nil)

	page := Render("task/" + strconv.Itoa(id))
	uassert.False(t, strings.Contains(page, "[x](javascript"))
	uassert.False(t, strings.Contains(page, "<b>"))
	uassert.True(t, strings.Contains(page, "Evil \\| \\[x\\]"))
}

func TestFormatting(t *testing.T) {
	uassert.Equal(t, "0 GNOT", gnot(0))
	uassert.Equal(t, "1 GNOT", gnot(1_000_000))
	uassert.Equal(t, "1.5 GNOT", gnot(1_500_000))
	uassert.Equal(t, "0.000001 GNOT", gnot(1))
	uassert.Equal(t, "33.3%", share(1, 3))
	uassert.Equal(t, "66.7%", share(2, 3))
	uassert.Equal(t, "100.0%", share(5, 5))
}
