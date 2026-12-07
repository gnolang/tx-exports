package deposit

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/maintenance/v6"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v6"
)

func TestPlainTransferSweepCloseAndReturn(cur realm, t *testing.T) {
	sponsor, observer := chain.PackageAddress("sponsor"), chain.PackageAddress("observer")
	refundTo := chain.PackageAddress("dao-treasury")
	coordinator, r1, r2 := chain.PackageAddress("coordinator"), chain.PackageAddress("reviewer-1"), chain.PackageAddress("reviewer-2")
	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Deposit fund", "", 0, 100, 200, 50, 0)
	treasury.AddPolicy(cross(cur), id, "ops", maintenance.PolicyPath(), 500000, 500000, false)
	maintenance.Configure(cross(cur), id, "ops", coordinator, string(r1)+","+string(r2), 2)

	addr := DepositAddress(id, "ops", refundTo)
	if addr != chain.DerivePkgSubAddr(realmPath, Subpath(id, "ops", refundTo)) ||
		Subpath(id, "ops", refundTo) != "1/ops.lane/"+string(refundTo) ||
		Subpath(id, "", refundTo) != "1/general/"+string(refundTo) {
		t.Fatalf("unexpected deposit derivation: %s", addr)
	}
	if DepositAddress(id, "", refundTo) == addr || DepositAddress(id, "ops", observer) == addr {
		t.Fatal("each bucket and refund address must get its own deposit address")
	}
	wantPanic(t, "unknown earmark", func() { DepositAddress(id, "missing", refundTo) })
	wantPanic(t, "refund address must be outside Earmarked", func() { DepositAddress(id, "ops", chain.PackageAddress(realmPath)) })
	wantPanic(t, "invalid Gno address", func() { DepositAddress(id, "ops", "g1bad") })
	wantPanic(t, "reserved policy lane name", func() { Subpath(id, "general", refundTo) })

	// A plain bank transfer waits while the fund is a draft.
	testing.IssueCoins(addr, chain.Coins{{Denom: budget.Denom, Amount: 40000}})
	testing.SetOriginCaller(observer)
	wantAbort(t, revive(func() { Sweep(cross(cur), id, "ops", refundTo) }), "the fund is still a draft; sweep after it opens")
	if GetDeposit(id, "ops", refundTo).State != "wait" {
		t.Fatal("a draft fund should keep deposits waiting")
	}

	testing.SetOriginCaller(sponsor)
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 100000}})
	treasury.Open(cross(cur), id)
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 1}})
	wantAbort(t, revive(func() { Sweep(cross(cur), id, "ops", refundTo) }),
		"send coins to the deposit address with a bank transfer, not attached to this call")
	testing.SetOriginSend(nil)

	// Anyone sweeps it into the earmark; the deposit address becomes the donor of record.
	testing.SetOriginCaller(observer)
	if got := Sweep(cross(cur), id, "ops", refundTo); got != 40000 {
		t.Fatalf("sweep got %d, want 40000", got)
	}
	if bucket := treasury.GetBucket(id, "ops"); bucket.Contributed != 40000 || bucket.Balance.Available != 40000 {
		t.Fatalf("unexpected ops bucket: %+v", bucket)
	}
	if balanceOf(addr, budget.Denom) != 0 {
		t.Fatal("swept coins must leave the deposit address")
	}
	view := GetDeposit(id, "ops", refundTo)
	if view.Contributed != 40000 || view.Waiting != 0 || view.State != "fund" || view.Redeemable {
		t.Fatalf("unexpected deposit view: %+v", view)
	}
	wantAbort(t, revive(func() { Sweep(cross(cur), id, "ops", refundTo) }), "nothing to sweep")
	wantAbort(t, revive(func() { Return(cross(cur), id, "ops", refundTo) }), "bucket is not redeemable")

	renderHas(t, Render(""), "Deposit addresses", "Open funds", "Deposit fund")
	renderHas(t, Render(":1"), "Deposit addresses", "General", "ops", "swept into the fund")
	renderHas(t, Render(":1/ops/"+string(refundTo)), string(addr), "In the fund", "40,000 ugnot", "/donor/"+string(addr))
	renderHas(t, Render(":1/general/"+string(refundTo)), "General fund")
	renderHas(t, Render(":1/ops/g1bad"), "Invalid refund address")
	renderHas(t, Render(":1/nope/"+string(refundTo)), "no earmark named")
	renderHas(t, Render(":1/ops"), "Add your refund address")
	renderHas(t, Render(":9"), "Fund not found")
	renderHas(t, Render(":x"), "Fund not found")

	// After close anyone returns the share; it lands at the refund address.
	testing.SetOriginCaller(sponsor)
	treasury.CloseIssuance(cross(cur), id)
	treasury.FinalizeClose(cross(cur), id)
	testing.SetOriginCaller(observer)
	if got := Return(cross(cur), id, "ops", refundTo); got != 40000 {
		t.Fatalf("return got %d, want 40000", got)
	}
	if balanceOf(refundTo, budget.Denom) != 40000 || balanceOf(addr, budget.Denom) != 0 {
		t.Fatal("the redeemed share must be forwarded to the refund address")
	}
	wantAbort(t, revive(func() { Return(cross(cur), id, "ops", refundTo) }), "no contribution to redeem")

	// Coins sent after close go back instead of being stranded.
	testing.IssueCoins(addr, chain.Coins{{Denom: budget.Denom, Amount: 7000}})
	if got := Sweep(cross(cur), id, "ops", refundTo); got != 0 || balanceOf(refundTo, budget.Denom) != 47000 {
		t.Fatalf("late deposit was not sent back: %d", got)
	}
	testing.IssueCoins(addr, chain.Coins{{Denom: "uother", Amount: 5}})
	wantAbort(t, revive(func() { Rescue(cross(cur), id, "ops", refundTo, budget.Denom) }), "use Sweep or Return for the fund's own asset")
	if got := Rescue(cross(cur), id, "ops", refundTo, "uother"); got != 5 || balanceOf(refundTo, "uother") != 5 {
		t.Fatalf("rescue got %d", got)
	}
	wantAbort(t, revive(func() { Rescue(cross(cur), id, "ops", refundTo, "uother") }), "nothing to rescue")
}

func TestExitWindowIsTheDonorsChoiceAndRetiredTeamsReturn(cur realm, t *testing.T) {
	sponsor, observer := chain.PackageAddress("sponsor"), chain.PackageAddress("observer")
	refundA, refundB := chain.PackageAddress("refund-a"), chain.PackageAddress("refund-b")
	coordinator, r1, r2 := chain.PackageAddress("coordinator"), chain.PackageAddress("reviewer-1"), chain.PackageAddress("reviewer-2")
	testing.SetHeight(300)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Exit window fund", "", 0, 100, 500, 50, 10)
	treasury.AddPolicy(cross(cur), id, "ops", maintenance.PolicyPath(), 500000, 500000, false)
	maintenance.Configure(cross(cur), id, "ops", coordinator, string(r1)+","+string(r2), 2)
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 100000}})
	treasury.Open(cross(cur), id)
	testing.SetOriginSend(nil)

	addrA := DepositAddress(id, "ops", refundA)
	testing.IssueCoins(addrA, chain.Coins{{Denom: budget.Denom, Amount: 30000}})
	testing.SetOriginCaller(observer)
	Sweep(cross(cur), id, "ops", refundA)

	// A queued limit change opens the team's exit window.
	testing.SetOriginCaller(sponsor)
	treasury.QueuePolicyCaps(cross(cur), id, "ops", 400000, 400000)
	testing.IssueCoins(addrA, chain.Coins{{Denom: budget.Denom, Amount: 1000}})
	testing.SetOriginCaller(observer)
	wantAbort(t, revive(func() { Sweep(cross(cur), id, "ops", refundA) }),
		"this team has a queued limit change; sweep after it is applied or canceled")
	wantAbort(t, revive(func() { Return(cross(cur), id, "ops", refundA) }),
		"during an exit window only the refund address can leave early")
	testing.SetOriginCaller(refundA)
	if got := Return(cross(cur), id, "ops", refundA); got != 30000 || balanceOf(refundA, budget.Denom) != 31000 {
		t.Fatalf("early exit got %d, refund balance %d", got, balanceOf(refundA, budget.Denom))
	}

	// Once the team is retired, anyone can send a donor's share home.
	testing.SetOriginCaller(sponsor)
	treasury.CancelPendingPolicyCaps(cross(cur), id, "ops")
	addrB := DepositAddress(id, "ops", refundB)
	testing.IssueCoins(addrB, chain.Coins{{Denom: budget.Denom, Amount: 20000}})
	testing.SetOriginCaller(observer)
	Sweep(cross(cur), id, "ops", refundB)
	testing.SetOriginCaller(sponsor)
	treasury.RetirePolicy(cross(cur), id, "ops")
	testing.SetOriginCaller(observer)
	if got := Return(cross(cur), id, "ops", refundB); got != 20000 || balanceOf(refundB, budget.Denom) != 20000 {
		t.Fatalf("retired return got %d", got)
	}
	testing.IssueCoins(addrB, chain.Coins{{Denom: budget.Denom, Amount: 500}})
	if got := Sweep(cross(cur), id, "ops", refundB); got != 0 || balanceOf(refundB, budget.Denom) != 20500 {
		t.Fatal("a deposit to a retired team must go back to the refund address")
	}
	renderHas(t, Render(":"+number(id)), "sent back: the team is retired")
	// The general bucket still takes deposits.
	addrG := DepositAddress(id, "", refundB)
	testing.IssueCoins(addrG, chain.Coins{{Denom: budget.Denom, Amount: 2500}})
	if got := Sweep(cross(cur), id, "", refundB); got != 2500 || treasury.GetBucket(id, "").Contributed != 102500 {
		t.Fatalf("general sweep got %d", got)
	}
}

func balanceOf(addr address, denom string) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, denom)
}

func wantAbort(t *testing.T, got any, want string) {
	t.Helper()
	if got != want {
		t.Errorf("abort got %v, want %q", got, want)
	}
}

func wantPanic(t *testing.T, want string, run func()) {
	t.Helper()
	defer func() { wantAbort(t, recover(), want) }()
	run()
}

func renderHas(t *testing.T, page string, parts ...string) {
	t.Helper()
	for _, part := range parts {
		if !strings.Contains(page, part) {
			t.Errorf("render missing %q in:\n%s", part, page)
		}
	}
}
