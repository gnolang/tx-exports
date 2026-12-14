package milestonevault

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"
)

const realmPath = "gno.land/r/g1dqv5pp72zw3t87pdapgdsh984kq397ukv7j6uq/milestonevault"

// Fixed test-only addresses (throwaway keys, deleted after generation).
var (
	client     = address("g12r9n57gtyn90k5ggcrwk5hglfepyvgmytgvgtd")
	freelancer = address("g1t99vtnflcj58g8fxu783vz0w6p55pxnfshgz3p")
	stranger   = address("g15xvqdc4000725nmqf530clvh887a5h260tlhw8")
)

func eqInt(t *testing.T, want, got int, what string) {
	t.Helper()
	if want != got {
		t.Fatalf("%s: want %d, got %d", what, want, got)
	}
}

func eqI64(t *testing.T, want, got int64, what string) {
	t.Helper()
	if want != got {
		t.Fatalf("%s: want %d, got %d", what, want, got)
	}
}

func isTrue(t *testing.T, cond bool, what string) {
	t.Helper()
	if !cond {
		t.Fatalf("expected true: %s", what)
	}
}

// panicsWith runs fn and requires a panic/abort containing substr.
// revive() is Gno's mechanism for catching cross-realm aborts, which a
// plain recover() cannot. The caller stages testing.SetRealm in the
// test frame before calling this.
func panicsWith(t *testing.T, substr string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected panic containing %q, got none", substr)
	}
	if !strings.Contains(toString(r), substr) {
		t.Fatalf("expected panic containing %q, got %q", substr, toString(r))
	}
}

// checkPanic asserts a revive() result contains substr. Payable entry
// points must be revived inline in the test frame: AssertOriginCall is
// frame-sensitive and fails through a helper.
func checkPanic(t *testing.T, r any, substr string) {
	t.Helper()
	if r == nil {
		t.Fatalf("expected panic containing %q, got none", substr)
	}
	if !strings.Contains(toString(r), substr) {
		t.Fatalf("expected panic containing %q, got %q", substr, toString(r))
	}
}

// localPanicsWith is panicsWith for plain (non-crossing) helpers,
// whose panics are local and caught with recover().
func localPanicsWith(t *testing.T, substr string, fn func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("expected panic containing %q, got none", substr)
		}
		if !strings.Contains(toString(r), substr) {
			t.Fatalf("expected panic containing %q, got %q", substr, toString(r))
		}
	}()
	fn()
}

func toString(r any) string {
	switch v := r.(type) {
	case string:
		return v
	case error:
		return v.Error()
	default:
		return strconv.Itoa(0) + " (non-string panic)"
	}
}

func realmAddr() address { return chain.PackageAddress(realmPath) }

func reset() {
	contracts = nil
	totalEscrow = 0
	totalPaid = 0
	totalRefund = 0
	paidCount = make(map[address]int)
	earnedTotal = make(map[address]int64)
	testing.SetOriginSend(nil)
}

// pay mirrors a real MsgCall -send: the envelope is staged for
// OriginSend and the coins land at the realm address.
func pay(amount int64) {
	if amount > 0 {
		coins := chain.Coins{chain.NewCoin(denom, amount)}
		testing.SetOriginSend(coins)
		testing.IssueCoins(realmAddr(), coins)
	} else {
		testing.SetOriginSend(nil)
	}
}

func balance(who address) int64 {
	return banker.NewReadonlyBanker().GetCoin(who, denom)
}

func TestHappyPathApprove(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(client))
	id := CreateContract(cross(cur), freelancer, "Landing page build", 3)
	eqInt(t, 1, id, "value")

	testing.SetRealm(testing.NewUserRealm(client))
	pay(2_000_000)
	idx := AddMilestone(cross(cur), id, "Design mockup", 2_000_000)
	eqInt(t, 0, idx, "value")
	eqI64(t, int64(2_000_000), totalEscrow, "amount")
	eqI64(t, int64(2_000_000), balance(realmAddr()), "amount")

	testing.SetRealm(testing.NewUserRealm(freelancer))
	pay(0)
	SubmitMilestone(cross(cur), id, idx, "https://example.com/mockup-v1")

	before := balance(freelancer)
	testing.SetRealm(testing.NewUserRealm(client))
	pay(0)
	ApproveMilestone(cross(cur), id, idx)

	eqI64(t, before+2_000_000, balance(freelancer), "amount")
	eqI64(t, int64(0), totalEscrow, "amount")
	eqI64(t, int64(2_000_000), totalPaid, "amount")
	paid, earned := Reputation(freelancer)
	eqInt(t, 1, paid, "value")
	eqI64(t, int64(2_000_000), earned, "amount")
	if GetContract(id).Milestones[0].Status != StatusPaid {
		t.Fatalf("status: want %s got %s", StatusPaid, GetContract(id).Milestones[0].Status)
	}
}

func TestRejectResubmitAndCancelRefund(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(client))
	id := CreateContract(cross(cur), freelancer, "Logo pack", 2)

	testing.SetRealm(testing.NewUserRealm(client))
	pay(1_000_000)
	AddMilestone(cross(cur), id, "First draft", 1_000_000)
	testing.SetRealm(testing.NewUserRealm(client))
	pay(500_000)
	AddMilestone(cross(cur), id, "Final files", 500_000)

	testing.SetRealm(testing.NewUserRealm(freelancer))
	pay(0)
	SubmitMilestone(cross(cur), id, 0, "draft link")

	testing.SetRealm(testing.NewUserRealm(client))
	pay(0)
	RejectMilestone(cross(cur), id, 0)
	m := GetContract(id).Milestones[0]
	if m.Status != StatusFunded {
		t.Fatalf("status: want %s got %s", StatusFunded, m.Status)
	}
	eqInt(t, 1, m.Rejections, "value")
	eqI64(t, int64(1_500_000), totalEscrow, "amount")

	// Cancel the untouched second milestone: full refund to client.
	before := balance(client)
	testing.SetRealm(testing.NewUserRealm(client))
	pay(0)
	CancelMilestone(cross(cur), id, 1)
	eqI64(t, before+500_000, balance(client), "amount")
	eqI64(t, int64(500_000), totalRefund, "amount")
	eqI64(t, int64(1_000_000), totalEscrow, "amount")
}

func TestAutoReleaseAfterReviewWindow(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(client))
	id := CreateContract(cross(cur), freelancer, "Docs writing", 1)

	testing.SetRealm(testing.NewUserRealm(client))
	pay(3_000_000)
	AddMilestone(cross(cur), id, "Chapter one", 3_000_000)

	testing.SetRealm(testing.NewUserRealm(freelancer))
	pay(0)
	SubmitMilestone(cross(cur), id, 0, "chapter link")

	// Too early: a stranger cannot force release inside the window.
	testing.SetRealm(testing.NewUserRealm(stranger))
	pay(0)
	panicsWith(t, "review window", func() {
		AutoRelease(cross(cur), id, 0)
	})

	// Skip past one day of block time, then anyone may release.
	testing.SkipHeights(20_000)
	before := balance(freelancer)
	testing.SetRealm(testing.NewUserRealm(stranger))
	pay(0)
	AutoRelease(cross(cur), id, 0)

	eqI64(t, before+3_000_000, balance(freelancer), "amount")
	m := GetContract(id).Milestones[0]
	if m.Status != StatusPaid {
		t.Fatalf("status: want %s got %s", StatusPaid, m.Status)
	}
	isTrue(t, m.AutoPaid, "auto paid")
}

func TestGuards(cur realm, t *testing.T) {
	reset()
	// Client cannot hire themselves; review window is bounded.
	testing.SetRealm(testing.NewUserRealm(client))
	panicsWith(t, "must differ", func() {
		CreateContract(cross(cur), client, "Self deal", 3)
	})
	testing.SetRealm(testing.NewUserRealm(client))
	panicsWith(t, "reviewDays", func() {
		CreateContract(cross(cur), freelancer, "Bad window", 99)
	})
	// Markdown injection in a title is rejected.
	testing.SetRealm(testing.NewUserRealm(client))
	panicsWith(t, "forbidden", func() {
		CreateContract(cross(cur), freelancer, "[click](evil)", 3)
	})

	testing.SetRealm(testing.NewUserRealm(client))
	id := CreateContract(cross(cur), freelancer, "Guarded job", 3)

	// Exact-payment validation (unit level: a payable crossing call
	// cannot be wrapped in a closure in tests, because
	// AssertOriginCall rightly rejects non-origin frames; the direct
	// happy-path calls above prove the origin path).
	testing.SetOriginSend(chain.Coins{chain.NewCoin(denom, 999_999)})
	localPanicsWith(t, "attach exactly", func() { mustExactPayment(1_000_000) })
	testing.SetOriginSend(chain.Coins{chain.NewCoin(denom, 1_000_000)})
	mustExactPayment(1_000_000)
	testing.SetOriginSend(nil)

	// Only the client may cancel/refund.
	testing.SetRealm(testing.NewUserRealm(client))
	pay(1_000_000)
	AddMilestone(cross(cur), id, "Guarded milestone", 1_000_000)
	testing.SetRealm(testing.NewUserRealm(stranger))
	pay(0)
	panicsWith(t, "only the client", func() {
		CancelMilestone(cross(cur), id, 0)
	})
	testing.SetRealm(testing.NewUserRealm(client))
	pay(0)
	panicsWith(t, "only the freelancer", func() {
		SubmitMilestone(cross(cur), id, 0, "not my job")
	})

	// A code realm cannot present the origin-send envelope as payment.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/wrapper"))
	testing.SetOriginSend(chain.Coins{chain.NewCoin(denom, 1_000_000)})
	checkPanic(t, revive(func() {
		TipFreelancer(cross(cur), id, 1_000_000)
	}), "invalid non-origin call")
	testing.SetOriginSend(nil)
}

func TestTipAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(client))
	id := CreateContract(cross(cur), freelancer, "Tip jar job", 5)

	before := balance(freelancer)
	testing.SetRealm(testing.NewUserRealm(stranger))
	pay(250_000)
	TipFreelancer(cross(cur), id, 250_000)
	eqI64(t, before+250_000, balance(freelancer), "amount")
	eqI64(t, int64(250_000), GetContract(id).Tips, "amount")
	eqI64(t, int64(0), totalEscrow, "amount")

	board := Render("")
	isTrue(t, strings.Contains(board, "MilestoneVault"), "check")
	isTrue(t, strings.Contains(board, "Tip jar job"), "check")
	detail := Render("contract/1")
	isTrue(t, strings.Contains(detail, "Review window"), "check")
	isTrue(t, strings.Contains(Render("help"), "AutoRelease"), "check")
	isTrue(t, strings.Contains(Render("leaderboard"), "leaderboard"), "check")
	isTrue(t, strings.Contains(Render("contract/99"), "Unknown contract"), "check")
	if gnot(1_500_000) != "1.5" {
		t.Fatalf("gnot format")
	}
	if gnot(2_000_000) != "2" {
		t.Fatalf("gnot format")
	}
	if gnot(1) != "0.000001" {
		t.Fatalf("gnot format")
	}
}
