package treasury

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	grantsPath    = "gno.land/r/demo/grants/v1"
	billsPath     = "gno.land/r/demo/bills/v1"
	emergencyPath = "gno.land/r/demo/emergency/v1"
)

func TestProgramLifecycle(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	recipient := chain.PackageAddress("recipient")
	observer := chain.PackageAddress("observer")
	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id := CreateProgram(cross(cur), "Village *repairs*", "", 100000, 20, 200, 80, 0)
	AddPolicy(cross(cur), id, "grants", grantsPath, 800000, 650000, false)
	AddPolicy(cross(cur), id, "bills", billsPath, 500000, 350000, false)
	AddPolicy(cross(cur), id, "emergency", emergencyPath, 700000, 400000, true)
	assertAbort(t, revive(func() { Open(cross(cur), id) }), "all policies must be registered before opening")

	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")
	testing.SetRealm(testing.NewCodeRealm(billsPath))
	RegisterPolicy(cross(cur), id, "bills")
	testing.SetRealm(testing.NewCodeRealm(emergencyPath))
	RegisterPolicy(cross(cur), id, "emergency")
	testing.SetOriginCaller(sponsor)
	assertAbort(t, revive(func() { Open(cross(cur), id) }), "attach a positive amount of ugnot only")
	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 1000000)
	Open(cross(cur), id)
	testing.SetOriginSend(nil)
	assertAbort(t, revive(func() { AddPolicy(cross(cur), id, "extra", "gno.land/r/demo/extra/v1", 1, 1, false) }),
		"policies can only be added to a draft")

	view := GetProgram(id)
	if view.Title != "Village *repairs*" || view.Status != Active || view.IssueEndHeight != 300 ||
		len(view.Policies) != 3 || !view.Policies[1].Registered || !view.Policies[2].CanBreachFloor ||
		view.General.Contributed != 1000000 || view.General.Donors != 1 {
		t.Fatalf("unexpected open view: %+v", view)
	}
	if check := CheckSpend(id, "grants", 1); check.PoolRoom != 900000 || check.GeneralRoom != 900000 || !check.Allowed {
		t.Fatalf("initial floor: %+v", check)
	}
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	g, available := Reserve(cross(cur), id, "grants", recipient, 600000, 150, "Repair bridge")
	if g != 1 || available != 300000 {
		t.Fatalf("first grant got (%d, %d), want (1, 300000)", g, available)
	}
	testing.SetRealm(testing.NewCodeRealm(billsPath))
	b, available := Reserve(cross(cur), id, "bills", recipient, 300000, 120, "Utility invoice")
	if b != 1 || available != 0 {
		t.Fatalf("bills got (%d, %d), want (1, 0)", b, available)
	}
	if check := CheckSpend(id, "bills", 100000); check.Allowed || check.BindingConstraint != "reserve_floor" || check.MaxAllowed != 0 {
		t.Fatalf("protected balance should block bills: %+v", check)
	}
	if check := CheckSpend(id, "bills", 200000); check.BindingConstraint != "shared_balance" || check.Shortfall != 200000 {
		t.Fatalf("cash shortfall should be distinguished: %+v", check)
	}
	assertAbort(t, revive(func() { Reserve(cross(cur), id, "bills", recipient, 100000, 150, "") }), "reserve floor exceeded")
	testing.SetRealm(testing.NewCodeRealm(emergencyPath))
	e, available := Reserve(cross(cur), id, "emergency", recipient, 100000, 155, "Urgent work")
	if e != 1 || available != 0 {
		t.Fatal("priority lane must be able to spend the protected reserve")
	}
	Approve(cross(cur), id, "emergency", e)
	usage := GetPeriodUsage(id, 0)
	if len(usage) != 3 || usage[1].Lane != "bills" || usage[1].Used != 300000 || usage[2].Used != 100000 {
		t.Fatalf("unexpected period usage: %+v", usage)
	}

	base := number(id)
	requireParts(t, Render(""), "Program Directory", "$help&func=CreateProgram", "Total value locked", programURL(id))
	requireParts(t, Render(base), "Village \\*repairs\\*", "data:image/svg+xml;base64,", "Protected reserve floor",
		"## Earmarks", "Utility invoice", base+"/check/bills/1", "$help&func=Withdraw")
	requireParts(t, Render(base+"/check/bills/100000"), "Spending Check", "FAIL", "Shared available",
		"Lane earmark", "General room", "Item cap", "Period budget", "Reserve floor", "Maximum reservable", "Shortfall")
	requireParts(t, Render(base+"/period/0"), "| bills | 300,000 ugnot", "check/bills/1", "$help&func=Fund")
	requireParts(t, Render(base+"/emergency/1"), "Urgent work", "$help&func=Withdraw")

	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	Cancel(cross(cur), id, "grants", g)
	if GetReservation(id, "grants", g).Status != Canceled || GetLanePeriodUsage(id, "grants", 0) != 0 {
		t.Fatal("cancel did not return the grant's period room")
	}
	testing.SetOriginCaller(observer)
	testing.SetHeight(119)
	assertAbort(t, revive(func() { Expire(cross(cur), id, "bills", b) }), "reservation has not reached its deadline")
	testing.SetHeight(120)
	requireParts(t, Render(base+"/bills/1"), "$help&func=Expire")
	testing.SetRealm(testing.NewCodeRealm(billsPath))
	assertAbort(t, revive(func() { Approve(cross(cur), id, "bills", b) }), "reservation deadline reached")
	testing.SetOriginCaller(observer)
	Expire(cross(cur), id, "bills", b)
	if GetReservation(id, "bills", b).Status != Expired || GetLanePeriodUsage(id, "bills", 0) != 0 ||
		GetProgram(id).CurrentPeriod != 1 {
		t.Fatal("expire must release the origin period at the rollover boundary")
	}

	assertAbort(t, revive(func() { UpdateReserveFloor(cross(cur), id, 0) }), "only the program sponsor can do that")
	testing.SetOriginCaller(sponsor)
	UpdateReserveFloor(cross(cur), id, 200000)
	if check := CheckSpend(id, "grants", 650000); !check.Allowed || check.PoolRoom != 700000 {
		t.Fatalf("floor update did not affect preflight: %+v", check)
	}
	requireParts(t, Render(base+"/check/grants/100000"), "PASS", "700,000 ugnot")
	CloseIssuance(cross(cur), id)
	requireParts(t, Render(base), "$help&func=FinalizeClose")
	testing.SetOriginCaller(observer)
	testing.SetHeight(143)
	FinalizeClose(cross(cur), id)
	testing.SetHeight(999)
	view = GetProgram(id)
	if view.Status != Closed || view.ClosedHeight != 143 || view.ClosedPeriod != 1 || view.CurrentPeriod != 1 || view.IssueClosedHeight != 120 ||
		view.Balance.Claimable != 1000000 || view.Balance.Available != 0 || view.ActiveReservations != 0 || view.UnpaidClaims != 100000 {
		t.Fatalf("unexpected closed view: %+v", view)
	}
	if GetClaim(id, budget.RefundLane, 0) != (ClaimView{}) {
		t.Fatal("v6 must not create a refund/0 claim")
	}
	assertAbort(t, revive(func() { Withdraw(cross(cur), id, budget.RefundLane, 0) }), "use Redeem for refunds")
	assertAbort(t, revive(func() { Withdraw(cross(cur), id, "emergency", e) }), "claim is payable only to its recipient")
	testing.SetOriginCaller(sponsor)
	assertAbort(t, revive(func() { PruneClosed(cross(cur), id) }),
		"pruning requires an unpruned closed program with no unpaid claims or pending reservations")

	testing.SetOriginCaller(recipient)
	Withdraw(cross(cur), id, "emergency", e)
	assertAbort(t, revive(func() { Withdraw(cross(cur), id, "emergency", e) }), "claim already paid")
	requireParts(t, Render(base), "$help&func=PruneClosed", "$help&func=Redeem")

	testing.SetOriginCaller(sponsor)
	if count := PruneClosed(cross(cur), id); count != 3 {
		t.Fatalf("pruned %d items, want 3", count)
	}
	view = GetProgram(id)
	view.Balance.AssertConserved()
	if !view.Pruned || view.UnpaidClaims != 0 || view.Balance.Claimable != 900000 || view.Balance.Paid != 100000 ||
		len(ListReservations(id, "bills", 0, 20)) != 0 || GetLanePeriodUsage(id, "emergency", 0) != 0 ||
		GetClaim(id, "emergency", e).Exists {
		t.Fatalf("unexpected pruned view: %+v", view)
	}
	for _, rule := range mustProgram(id).policies {
		if rule.items != nil || rule.usage != nil {
			t.Fatal("pruning retained an AVL tree")
		}
	}
	if got := Redeem(cross(cur), id, ""); got != 900000 {
		t.Fatalf("sponsor redeem after prune got %d, want 900000", got)
	}
	assertAbort(t, revive(func() { Redeem(cross(cur), id, "") }), "no contribution to redeem")
	cash, owed := GetTreasuryBalance()
	if cash != 0 || owed != 0 {
		t.Fatalf("withdrawals and redemptions did not drain program balances: %d, %d", cash, owed)
	}
	requireParts(t, Render(base+"/emergency/1"), "Reservation records were pruned")
	assertAbort(t, revive(func() { PruneClosed(cross(cur), id) }),
		"pruning requires an unpruned closed program with no unpaid claims or pending reservations")
}

func TestEarmarkSplitIsolationPartialAndRelease(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	donorA := chain.PackageAddress("donor-a")
	recipient := chain.PackageAddress("recipient")
	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id := CreateProgram(cross(cur), "Earmark split", "", 50, 100, 200, 50, 0)
	AddPolicy(cross(cur), id, "grants", grantsPath, 500, 500, false)
	AddPolicy(cross(cur), id, "bills", billsPath, 500, 500, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")
	testing.SetRealm(testing.NewCodeRealm(billsPath))
	RegisterPolicy(cross(cur), id, "bills")

	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 100)
	Open(cross(cur), id)
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(donorA)
	prepareCoins(budget.Denom, 80)
	Fund(cross(cur), id, "grants")
	testing.SetOriginSend(nil)

	if check := CheckSpend(id, "bills", 120); check.Allowed || check.BindingConstraint != "earmarked_elsewhere" ||
		check.ElsewhereEarmarked != 80 || check.EarmarkRoom != 0 || check.GeneralRoom != 50 {
		t.Fatalf("bills check expected earmarked_elsewhere: %+v", check)
	}
	testing.SetRealm(testing.NewCodeRealm(billsPath))
	assertAbort(t, revive(func() { Reserve(cross(cur), id, "bills", recipient, 120, 130, "") }),
		"funds are earmarked for another lane")
	requireParts(t, Render(number(id)+"/check/bills/120"), "Money exists, but it is earmarked for other lanes", "Earmarked elsewhere")

	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	item1, spendable := Reserve(cross(cur), id, "grants", recipient, 110, 130, "Bridge part")
	if item1 != 1 || spendable != 20 {
		t.Fatalf("earmark-first reserve got (%d, %d), want (1, 20)", item1, spendable)
	}
	r1 := GetReservation(id, "grants", item1)
	if r1.Requested != 110 || r1.Amount != 110 || r1.FromEarmark != 80 || r1.FromGeneral != 30 {
		t.Fatalf("unexpected split on reservation: %+v", r1)
	}

	assertAbort(t, revive(func() { ApprovePartial(cross(cur), id, "grants", item1, 90, "") }),
		"partial approval requires a note")
	assertAbort(t, revive(func() { ApprovePartial(cross(cur), id, "grants", item1, 111, "too much") }),
		"approved amount exceeds reserved amount")

	ApprovePartial(cross(cur), id, "grants", item1, 60, "Reduced scope")
	r1 = GetReservation(id, "grants", item1)
	if r1.Status != Approved || r1.Requested != 110 || r1.Amount != 60 ||
		r1.FromEarmark != 60 || r1.FromGeneral != 0 || r1.Note != "Reduced scope" {
		t.Fatalf("unexpected partial approval: %+v", r1)
	}
	if GetLanePeriodUsage(id, "grants", 0) != 60 {
		t.Fatalf("period usage not reduced after partial approval: %d", GetLanePeriodUsage(id, "grants", 0))
	}
	gb := GetBucket(id, "")
	eb := GetBucket(id, "grants")
	if gb.Balance.Available != 100 || gb.Balance.Reserved != 0 || eb.Balance.Available != 20 || eb.Balance.Claimable != 60 {
		t.Fatalf("buckets after partial approval: general=%+v earmark=%+v", gb.Balance, eb.Balance)
	}
	requireParts(t, Render(number(id)+"/grants/1"), "Requested", "Reduced scope", "From earmark")

	item2, _ := Reserve(cross(cur), id, "grants", recipient, 40, 130, "Rejected split")
	Reject(cross(cur), id, "grants", item2)
	gb = GetBucket(id, "")
	eb = GetBucket(id, "grants")
	if gb.Balance.Available != 100 || eb.Balance.Available != 20 || GetLanePeriodUsage(id, "grants", 0) != 60 {
		t.Fatalf("reject did not return parts to their buckets: general=%+v earmark=%+v", gb.Balance, eb.Balance)
	}

	testing.SetOriginCaller(recipient)
	Withdraw(cross(cur), id, "grants", item1)
	if GetBucket(id, "grants").Balance.Paid != 60 || GetBucket(id, "grants").Balance.Claimable != 0 {
		t.Fatalf("withdraw did not debit earmark claimable: %+v", GetBucket(id, "grants").Balance)
	}
}

func TestProRataThreeDonorsAndLapse(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	d1 := chain.PackageAddress("donor-1")
	d2 := chain.PackageAddress("donor-2")
	d3 := chain.PackageAddress("donor-3")
	recipient := chain.PackageAddress("recipient")
	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id := CreateProgram(cross(cur), "Pro rata", "", 0, 100, 200, 50, 0)
	AddPolicy(cross(cur), id, "grants", grantsPath, 1000, 1000, false)
	AddPolicy(cross(cur), id, "bills", billsPath, 1000, 1000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")
	testing.SetRealm(testing.NewCodeRealm(billsPath))
	RegisterPolicy(cross(cur), id, "bills")

	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 101)
	Open(cross(cur), id)
	testing.SetOriginCaller(d1)
	prepareCoins(budget.Denom, 103)
	Fund(cross(cur), id, "")
	testing.SetOriginCaller(d2)
	prepareCoins(budget.Denom, 100)
	Fund(cross(cur), id, "")

	testing.SetOriginCaller(d1)
	prepareCoins(budget.Denom, 7)
	Fund(cross(cur), id, "bills")
	testing.SetOriginCaller(d2)
	prepareCoins(budget.Denom, 11)
	Fund(cross(cur), id, "bills")
	testing.SetOriginCaller(d3)
	prepareCoins(budget.Denom, 13)
	Fund(cross(cur), id, "bills")
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewCodeRealm(billsPath))
	b1, _ := Reserve(cross(cur), id, "bills", recipient, 10, 130, "Bill")
	Approve(cross(cur), id, "bills", b1)

	testing.SetOriginCaller(d3)
	prepareCoins(budget.Denom, 60)
	Fund(cross(cur), id, "grants")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	g1, _ := Reserve(cross(cur), id, "grants", recipient, 40, 130, "Will lapse")
	testing.SetOriginCaller(sponsor)
	RetirePolicy(cross(cur), id, "grants")
	testing.SetOriginCaller(d1)
	prepareCoins(budget.Denom, 5)
	assertAbort(t, revive(func() { Fund(cross(cur), id, "grants") }), "lane is retired")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	assertAbort(t, revive(func() { Reserve(cross(cur), id, "grants", recipient, 1, 130, "") }), "lane is retired")

	testing.SetOriginCaller(d3)
	if eb := GetBucket(id, "grants"); eb.Redeemable {
		t.Fatalf("retired lane with open hold must not be redeemable: %+v", eb)
	}
	assertAbort(t, revive(func() { Redeem(cross(cur), id, "grants") }), "open holds must finish before an early exit")
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	Reject(cross(cur), id, "grants", g1)
	if eb := GetBucket(id, "grants"); eb.Lapsed != 0 || eb.Balance.Available != 60 || eb.Balance.Funded != 60 || !eb.Redeemable {
		t.Fatalf("rejected reservation should return to retired earmark: %+v", eb)
	}
	testing.SetOriginCaller(d3)
	if got := Redeem(cross(cur), id, "grants"); got != 60 {
		t.Fatalf("retired lane redeem after hold resolved got %d, want 60", got)
	}
	testing.SetOriginCaller(sponsor)
	CloseIssuance(cross(cur), id)
	FinalizeClose(cross(cur), id)

	requireParts(t, Render(number(id)+"/donor/"+string(d1)), "Donor Receipt", "General", "bills", "$help&func=Redeem")
	requireParts(t, Render(number(id)+"/earmark/bills"), "Earmark · bills", "## Donors", string(d1), string(d2), string(d3))
	requireParts(t, Render(number(id)+"/earmark/general"), "General fund", "## Donors", string(sponsor))

	entries := ListDonors(id, "bills", 0, 20)
	if len(entries) != 3 || string(entries[0].Donor) >= string(entries[1].Donor) || string(entries[1].Donor) >= string(entries[2].Donor) {
		t.Fatalf("ListDonors not sorted: %+v", entries)
	}

	sumBills := int64(0)
	for _, donor := range []address{d1, d2, d3} {
		testing.SetOriginCaller(donor)
		sumBills += Redeem(cross(cur), id, "bills")
	}
	if sumBills != 21 {
		t.Fatalf("bills odd redemptions summed to %d, want 21", sumBills)
	}
	if GetBucket(id, "bills").Balance.Claimable != 10 {
		t.Fatalf("only the approved bill claim should remain claimable: %+v", GetBucket(id, "bills").Balance)
	}

	sumGen := int64(0)
	for _, donor := range []address{sponsor, d1, d2} {
		testing.SetOriginCaller(donor)
		sumGen += Redeem(cross(cur), id, "")
	}
	if sumGen != 304 {
		t.Fatalf("general odd redemptions summed to %d, want 304", sumGen)
	}
	if dv := GetDonor(id, d1); len(dv.Stakes) != 2 || dv.Stakes[0].Contributed != 0 || dv.Stakes[0].Redeemed == 0 {
		t.Fatalf("donor view after redemption: %+v", dv)
	}

	// Verify tiny rounding-to-zero donor still allows all 3 donors to redeem exact pool (2 ugnot across 3 equal donors).
	testing.SetOriginCaller(sponsor)
	id2 := CreateProgram(cross(cur), "Tiny pool", "", 0, 100, 200, 50, 0)
	AddPolicy(cross(cur), id2, "grants", grantsPath, 100, 100, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id2, "grants")
	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 1)
	Open(cross(cur), id2)
	testing.SetOriginCaller(d1)
	prepareCoins(budget.Denom, 1)
	Fund(cross(cur), id2, "")
	testing.SetOriginCaller(d2)
	prepareCoins(budget.Denom, 1)
	Fund(cross(cur), id2, "")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	t1, _ := Reserve(cross(cur), id2, "grants", recipient, 1, 130, "One ugnot")
	Approve(cross(cur), id2, "grants", t1)
	testing.SetOriginCaller(sponsor)
	CloseIssuance(cross(cur), id2)
	FinalizeClose(cross(cur), id2)
	tinySum := int64(0)
	for _, donor := range []address{sponsor, d1, d2} {
		testing.SetOriginCaller(donor)
		tinySum += Redeem(cross(cur), id2, "")
	}
	if tinySum != 2 {
		t.Fatalf("3-donor tiny pool sum got %d, want 2", tinySum)
	}
}

func TestExitWindowFreezeLateLaneAndTokenRegistration(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	donor := chain.PackageAddress("donor")
	recipient := chain.PackageAddress("recipient")
	observer := chain.PackageAddress("observer")
	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id := CreateProgram(cross(cur), "Timelocked controls", "", 0, 100, 300, 50, 10)
	AddPolicy(cross(cur), id, "grants", grantsPath, 200, 200, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")
	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 500)
	Open(cross(cur), id)
	testing.SetOriginCaller(donor)
	prepareCoins(budget.Denom, 100)
	Fund(cross(cur), id, "grants")
	testing.SetOriginSend(nil)

	testing.SetOriginCaller(donor)
	assertAbort(t, revive(func() { Redeem(cross(cur), id, "grants") }), "bucket is not redeemable")

	testing.SetOriginCaller(sponsor)
	eta := QueuePolicyCaps(cross(cur), id, "grants", 400, 300)
	if eta != 110 {
		t.Fatalf("eta got %d, want 110", eta)
	}
	if !GetBucket(id, "grants").Redeemable {
		t.Fatal("earmark bucket must be redeemable during exit window")
	}
	requireParts(t, Render(number(id)), "exit window open, limit change from block 110")

	testing.SetHeight(109)
	testing.SetOriginCaller(donor)
	if got := Redeem(cross(cur), id, "grants"); got != 100 {
		t.Fatalf("exit window redeem got %d, want 100", got)
	}
	// Earmarked deposits wait until the queued change is applied or canceled.
	testing.SetOriginCaller(donor)
	prepareCoins(budget.Denom, 50)
	assertAbort(t, revive(func() { Fund(cross(cur), id, "grants") }),
		"this team has a queued limit change; deposit after it is applied or canceled")
	testing.SetOriginSend(nil)

	testing.SetHeight(110)
	testing.SetOriginCaller(donor)
	ExecutePolicyCaps(cross(cur), id, "grants")
	prepareCoins(budget.Denom, 50)
	Fund(cross(cur), id, "grants")
	testing.SetOriginSend(nil)
	assertAbort(t, revive(func() { Redeem(cross(cur), id, "grants") }), "bucket is not redeemable")

	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	approvedItem, _ := Reserve(cross(cur), id, "grants", recipient, 30, 140, "Approved before freeze")
	Approve(cross(cur), id, "grants", approvedItem)
	pendingItem, _ := Reserve(cross(cur), id, "grants", recipient, 20, 140, "Pending during freeze")
	rejectItem, _ := Reserve(cross(cur), id, "grants", recipient, 15, 140, "Reject during freeze")

	testing.SetOriginCaller(sponsor)
	FreezeLane(cross(cur), id, "grants")
	if check := CheckSpend(id, "grants", 10); check.Allowed || check.BindingConstraint != "lane_frozen" || check.MaxAllowed != 0 || check.Shortfall != 10 {
		t.Fatalf("frozen CheckSpend: %+v", check)
	}
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	assertAbort(t, revive(func() { Reserve(cross(cur), id, "grants", recipient, 10, 140, "") }), "lane is frozen")
	assertAbort(t, revive(func() { Approve(cross(cur), id, "grants", pendingItem) }), "lane is frozen")
	assertAbort(t, revive(func() { ApprovePartial(cross(cur), id, "grants", pendingItem, 10, "partial") }), "lane is frozen")
	Reject(cross(cur), id, "grants", rejectItem)
	testing.SetOriginCaller(recipient)
	Withdraw(cross(cur), id, "grants", approvedItem)

	testing.SetOriginCaller(sponsor)
	unfreezeETA := QueueUnfreezeLane(cross(cur), id, "grants")
	if unfreezeETA != 120 {
		t.Fatalf("unfreeze ETA got %d, want 120", unfreezeETA)
	}
	FreezeLane(cross(cur), id, "grants")
	if GetProgram(id).Policies[0].PendingUnfreezeETA != 0 {
		t.Fatal("FreezeLane must clear a pending unfreeze")
	}
	QueueUnfreezeLane(cross(cur), id, "grants")
	testing.SetHeight(119)
	testing.SetOriginCaller(observer)
	assertAbort(t, revive(func() { ExecuteUnfreezeLane(cross(cur), id, "grants") }), "governance change is timelocked until block 120")
	testing.SetHeight(120)
	ExecuteUnfreezeLane(cross(cur), id, "grants")
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	Approve(cross(cur), id, "grants", pendingItem)

	testing.SetOriginCaller(sponsor)
	lateETA := QueueAddPolicy(cross(cur), id, "late", billsPath, 100, 50, false)
	if lateETA != 130 || len(GetProgram(id).PendingPolicies) != 1 {
		t.Fatalf("pending late policy not recorded: eta=%d view=%+v", lateETA, GetProgram(id).PendingPolicies)
	}
	assertAbort(t, revive(func() { QueueAddPolicy(cross(cur), id, "late", billsPath, 100, 50, false) }), "policy lane already added")
	CancelPendingPolicy(cross(cur), id, "late")
	if len(GetProgram(id).PendingPolicies) != 0 {
		t.Fatal("CancelPendingPolicy did not remove pending lane")
	}
	QueueAddPolicy(cross(cur), id, "late", billsPath, 100, 50, false)
	testing.SetHeight(130)
	testing.SetOriginCaller(observer)
	ExecuteAddPolicy(cross(cur), id, "late")
	testing.SetOriginCaller(donor)
	prepareCoins(budget.Denom, 25)
	Fund(cross(cur), id, "late")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewCodeRealm(billsPath))
	assertAbort(t, revive(func() { Reserve(cross(cur), id, "late", recipient, 10, 150, "") }), "policy is not registered")
	RegisterPolicy(cross(cur), id, "late")
	lateItem, _ := Reserve(cross(cur), id, "late", recipient, 10, 150, "Late lane spend")
	Approve(cross(cur), id, "late", lateItem)

	// Token registration squatting protection: grc20.NewToken binds token.ID() to the active realm,
	// and RegisterToken requires the canonical key TokenKey(token).
	tokenRealm := testing.NewCodeRealm("gno.land/r/demo/credits/v1")
	evilRealm := testing.NewCodeRealm("gno.land/r/demo/squatter/v1")
	testing.SetRealm(tokenRealm)
	tok, _ := grc20.NewToken("Credits", "CRED", 2, 0, cur)
	tokKey := TokenKey(tok)
	if len(tokKey) != 25 || tokKey[0] != 't' {
		t.Fatalf("unexpected canonical token key: %q", tokKey)
	}
	assertPanic(t, "expected a GRC20 token created with grc20.NewToken", func() { TokenKey(nil) })
	testing.SetOriginCaller(observer)
	assertAbort(t, revive(func() { RegisterToken(cross(cur), tokKey, tok) }),
		"only the token's creating realm can register it")
	testing.SetRealm(evilRealm)
	assertAbort(t, revive(func() { RegisterToken(cross(cur), tokKey, tok) }),
		"only the token's creating realm can register it")
	testing.SetRealm(tokenRealm)
	assertAbort(t, revive(func() { RegisterToken(cross(cur), "cred", tok) }),
		"token key must equal TokenKey(token)")
	RegisterToken(cross(cur), tokKey, tok)
	if GetRegisteredToken(tokKey) != tok {
		t.Fatal("registered token not retrievable by canonical TokenKey")
	}
	assertAbort(t, revive(func() { RegisterToken(cross(cur), tokKey, tok) }), "token key already registered")
	assertAbort(t, revive(func() { RegisterToken(cross(cur), "cred2", tok) }), "token key must equal TokenKey(token)")
}

func TestPolicyRegistrationAndPagination(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	outsider := chain.PackageAddress("outsider")
	testing.SetOriginCaller(sponsor)
	testing.SetHeight(10)
	id := CreateProgram(cross(cur), "", "", 0, 10, 50, 10, 0)
	assertAbort(t, revive(func() { Open(cross(cur), id) }), "opening requires a draft with at least one policy")
	AddPolicy(cross(cur), id, "lane0", grantsPath, 30, 20, false)
	assertAbort(t, revive(func() { AddPolicy(cross(cur), id, "lane0", billsPath, 30, 20, false) }), "policy lane already added")
	for _, reserved := range []string{"check", "donor", "earmark", "general", "page", "refund", "period"} {
		assertAbort(t, revive(func() { AddPolicy(cross(cur), id, reserved, billsPath, 30, 20, false) }), "reserved policy lane name")
	}
	assertAbort(t, revive(func() { AddPolicy(cross(cur), id, "lane1", realmPath, 30, 20, false) }), "expected a versioned policy realm path")
	assertAbort(t, revive(func() { AddPolicy(cross(cur), id, "lane1", "gno.land/r/demo/no-version", 30, 20, false) }), "expected a versioned policy realm path")
	assertAbort(t, revive(func() { AddPolicy(cross(cur), id, "lane1", "gno.land/r/demo/v1/v2", 30, 20, false) }), "expected a versioned policy realm path")
	assertAbort(t, revive(func() { AddPolicy(cross(cur), id, "lane1", billsPath, 10, 20, false) }), "policy caps require 0 < item cap <= period cap")
	assertAbort(t, revive(func() { RegisterPolicy(cross(cur), id, "lane0") }), "caller is not the pinned policy for this lane")

	testing.SetRealm(runtime.NewRealm(outsider, grantsPath))
	assertAbort(t, revive(func() { RegisterPolicy(cross(cur), id, "lane0") }), "caller is not the pinned policy for this lane")
	testing.SetRealm(runtime.NewRealm(chain.PackageAddress(grantsPath), billsPath))
	assertAbort(t, revive(func() { RegisterPolicy(cross(cur), id, "lane0") }), "caller is not the pinned policy for this lane")
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	assertAbort(t, revive(func() { Reserve(cross(cur), id, "lane0", outsider, 1, 11, "") }), "policy is not registered")
	RegisterPolicy(cross(cur), id, "lane0")
	assertAbort(t, revive(func() { RegisterPolicy(cross(cur), id, "lane0") }),
		"policy registration requires an unregistered lane in a draft or active program")
	testing.SetOriginCaller(outsider)
	assertAbort(t, revive(func() { AddPolicy(cross(cur), id, "lane1", billsPath, 30, 20, false) }), "only the program sponsor can do that")
	assertAbort(t, revive(func() { Reserve(cross(cur), id, "lane0", outsider, 1, 11, "") }), "caller is not the pinned policy for this lane")

	testing.SetOriginCaller(sponsor)
	AddPolicy(cross(cur), id, "lane1", grantsPath, 30, 20, false)
	for i := int64(2); i < 8; i++ {
		AddPolicy(cross(cur), id, "lane"+number(i), "gno.land/r/demo/policy/v"+number(i), 30, 20, false)
	}
	assertAbort(t, revive(func() { AddPolicy(cross(cur), id, "lane8", emergencyPath, 30, 20, false) }), "a program can have at most 8 policies")
	view := GetProgram(id)
	if len(view.Policies) != 8 || view.Policies[7].Lane != "lane7" {
		t.Fatal("eight distinct lanes must be stored in insertion order")
	}
	assertPanic(t, "program is not accepting reservations", func() { CheckSpend(id, "lane0", 1) })
	for i := 0; i < 22; i++ {
		CreateProgram(cross(cur), "", "", 0, 10, 50, 10, 0)
	}
	page := ListPrograms(1, 3)
	if len(page) != 3 || page[0].ID != id+21 || page[1].ID != id+20 || page[2].ID != id+19 {
		t.Fatalf("program pagination across digit boundaries: %+v", page)
	}
	if len(ListPrograms(int(id+22), 20)) != 0 {
		t.Fatal("offset beyond the last program must return an empty list")
	}
	requireParts(t, Render(""), "Page 1 of 2", ":page/2")
	assertPanic(t, "offset must be non-negative and limit must be 1 to 20", func() { ListPrograms(-1, 20) })
	assertPanic(t, "offset must be non-negative and limit must be 1 to 20", func() { ListReservations(id, "lane0", 0, 21) })
}

func TestItemIDsAndAutomaticIssuanceCutoff(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	recipient := chain.PackageAddress("recipient")
	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id := CreateProgram(cross(cur), "", "", 0, 2, 5, 10, 0)
	AddPolicy(cross(cur), id, "grants", grantsPath, 100, 20, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")
	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 200)
	Open(cross(cur), id)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	assertAbort(t, revive(func() { Reserve(cross(cur), id, "grants", recipient, 21, 105, "") }), "item cap exceeded")
	assertAbort(t, revive(func() { Reserve(cross(cur), id, "grants", chain.PackageAddress(realmPath), 1, 105, "") }),
		"the treasury cannot be an item recipient")
	for expected := int64(1); expected <= 12; expected++ {
		item, _ := Reserve(cross(cur), id, "grants", recipient, 1, 110, "")
		if item != expected {
			t.Fatalf("item ID %d, want %d", item, expected)
		}
		Reject(cross(cur), id, "grants", item)
	}
	page := ListReservations(id, "grants", 8, 3)
	if len(page) != 3 || page[0].ID != 9 || page[1].ID != 10 || page[2].ID != 11 {
		t.Fatalf("reservation pagination across digit boundaries: %+v", page)
	}
	testing.SetHeight(105)
	if GetProgram(id).Status != IssuanceClosed {
		t.Fatal("issuance must close at its scheduled height")
	}
	assertAbort(t, revive(func() { Reserve(cross(cur), id, "grants", recipient, 1, 110, "") }), "program is not accepting reservations")
	testing.SetHeight(180)
	FinalizeClose(cross(cur), id)
	if view := GetProgram(id); view.ClosedPeriod != 2 || view.ClosedHeight != 180 || view.IssueClosedHeight != 105 {
		t.Fatalf("automatic issuance close: %+v", view)
	}
}

func TestTimelockedChangesAndRealmSponsorTransfer(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	observer := chain.PackageAddress("observer")
	next := testing.NewCodeRealm("gno.land/r/demo/dao/v1")
	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id := CreateProgram(cross(cur), "Two lanes", "", 400, 20, 80, 20, 5)
	AddPolicy(cross(cur), id, "grants", grantsPath, 500, 300, false)
	AddPolicy(cross(cur), id, "repairs", grantsPath, 800, 600, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")
	RegisterPolicy(cross(cur), id, "repairs")
	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 1000)
	Open(cross(cur), id)
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	grant, _ := Reserve(cross(cur), id, "grants", observer, 50, 115, "")
	repair, _ := Reserve(cross(cur), id, "repairs", observer, 100, 115, "")
	Approve(cross(cur), id, "repairs", repair)
	if grant != 1 || repair != 1 || GetReservation(id, "grants", grant).Status != Reserved {
		t.Fatal("one realm must use distinct item sequences for both lanes")
	}

	testing.SetOriginCaller(sponsor)
	assertAbort(t, revive(func() { UpdateReserveFloor(cross(cur), id, 200) }),
		"governance delay requires QueueReserveFloor and ExecuteReserveFloor")
	if QueueReserveFloor(cross(cur), id, 200) != 105 ||
		QueuePolicyCaps(cross(cur), id, "grants", 900, 800) != 105 {
		t.Fatal("changes must become executable at the queued height")
	}
	testing.SetOriginCaller(observer)
	testing.SetHeight(104)
	assertAbort(t, revive(func() { ExecuteReserveFloor(cross(cur), id) }), "governance change is timelocked until block 105")
	assertAbort(t, revive(func() { ExecutePolicyCaps(cross(cur), id, "grants") }), "governance change is timelocked until block 105")
	testing.SetHeight(105)
	ExecuteReserveFloor(cross(cur), id)
	ExecutePolicyCaps(cross(cur), id, "grants")
	view := GetProgram(id)
	if view.ReserveFloor != 200 || view.PendingFloorETA != 0 || view.Policies[0].ItemCap != 800 ||
		view.Policies[0].PendingCapsETA != 0 || view.Policies[1].ItemCap != 600 || GetLanePeriodUsage(id, "grants", 0) != 50 {
		t.Fatalf("incorrect governance execution: %+v", view)
	}
	testing.SetOriginCaller(sponsor)
	QueueReserveFloor(cross(cur), id, 0)
	CancelPendingReserveFloor(cross(cur), id)
	QueuePolicyCaps(cross(cur), id, "grants", 10, 10)
	CancelPendingPolicyCaps(cross(cur), id, "grants")
	QueueReserveFloor(cross(cur), id, 50)
	QueueAddPolicy(cross(cur), id, "late", billsPath, 100, 100, false)
	FreezeLane(cross(cur), id, "grants")
	QueueUnfreezeLane(cross(cur), id, "grants")
	ProposeSponsorTransfer(cross(cur), id, next.Address())
	view = GetProgram(id)
	if view.Sponsor != sponsor || view.PendingSponsor != next.Address() {
		t.Fatal("nomination must preserve the current sponsor until acceptance")
	}
	testing.SetOriginCaller(observer)
	assertAbort(t, revive(func() { AcceptSponsorTransfer(cross(cur), id) }), "only the pending sponsor can accept")
	testing.SetRealm(next)
	AcceptSponsorTransfer(cross(cur), id)
	if view = GetProgram(id); view.Sponsor != next.Address() || view.PendingSponsor != "" ||
		view.PendingFloorETA != 0 || len(view.PendingPolicies) != 0 || view.Policies[0].PendingUnfreezeETA != 0 {
		t.Fatalf("sponsor transfer must clear all pending governance: %+v", view)
	}
	CloseIssuance(cross(cur), id)
}

func TestDraftHygieneAndNativeAssetCustody(cur realm, t *testing.T) {
	sponsor, donor := chain.PackageAddress("sponsor"), chain.PackageAddress("donor")
	initialCash, initialOwed := GetTreasuryBalance()
	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	assertAbort(t, revive(func() { CreateProgram(cross(cur), "Bad delay", "", 0, 10, 20, 10, -1) }),
		"governance delay must be 0 to 2147483647 blocks")
	assertAbort(t, revive(func() { CreateProgram(cross(cur), "Missing token", "grc20:credit", 0, 10, 20, 10, 0) }),
		"GRC20 token is not registered")
	id := CreateProgram(cross(cur), "Draft", "", 0, 10, 20, 10, 0)
	AddPolicy(cross(cur), id, "grants", grantsPath, 100, 100, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")
	testing.SetOriginCaller(sponsor)
	RemovePolicy(cross(cur), id, "grants")
	AddPolicy(cross(cur), id, "grants", grantsPath, 50, 50, false)
	if GetProgram(id).Policies[0].Registered {
		t.Fatal("re-added lane cannot inherit registration")
	}
	ProposeSponsorTransfer(cross(cur), id, donor)
	CancelDraft(cross(cur), id)
	if view := GetProgram(id); view.Status != Canceled || len(view.Policies) != 0 || view.PendingSponsor != "" {
		t.Fatal("canceled draft must clear lanes and its pending sponsor")
	}

	id = CreateProgram(cross(cur), "Native asset", "uother", 0, 10, 20, 10, 0)
	AddPolicy(cross(cur), id, "grants", grantsPath, 50, 50, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")
	testing.SetOriginCaller(sponsor)
	assertAbort(t, revive(func() { OpenFromBanker(cross(cur), id, nil, 100) }), "funding requires a canonical banker")
	testing.SetOriginCaller(sponsor)
	prepareCoins("uother", 100)
	Open(cross(cur), id)
	testing.SetOriginCaller(donor)
	prepareCoins("uother", 100)
	Fund(cross(cur), id, "")
	testing.SetOriginSend(nil)
	if cash, owed := GetTreasuryAssetBalance("uother"); cash != 200 || owed != 200 {
		t.Fatalf("third-party funding did not credit native custody: %d, %d", cash, owed)
	}
	if cash, owed := GetTreasuryBalance(); cash != initialCash || owed != initialOwed {
		t.Fatalf("unrelated ugnot changed: %d, %d", cash, owed)
	}
	testing.SetOriginCaller(sponsor)
	QueuePolicyCaps(cross(cur), id, "grants", 100, 100)
	if policy := GetProgram(id).Policies[0]; policy.ItemCap != 100 || policy.PendingCapsETA != 0 {
		t.Fatal("zero-delay changes must apply in the same call")
	}
}

// Test (a): Bank-run scenario from review — A and B each fund 100,000,000 into lane "grants",
// 100,000,000 is reserved; early exit is blocked while held, and after approval both receive
// exactly 50,000,000 (verified both on retired early exit and on close).
func TestBankRunBlockedWhileHeld(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	alice := chain.PackageAddress("alice")
	bob := chain.PackageAddress("bob")
	recipient := chain.PackageAddress("recipient")

	// Path 1: early exit (retired lane) blocked while held, equal 50,000,000 each after approval.
	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id := CreateProgram(cross(cur), "Bank run early exit", "", 0, 100, 200, 50, 10)
	AddPolicy(cross(cur), id, "grants", grantsPath, 200000000, 200000000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")

	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 100000)
	Open(cross(cur), id)
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 100000000)
	Fund(cross(cur), id, "grants")
	testing.SetOriginCaller(bob)
	prepareCoins(budget.Denom, 100000000)
	Fund(cross(cur), id, "grants")
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	item, _ := Reserve(cross(cur), id, "grants", recipient, 100000000, 140, "Big grant")

	testing.SetOriginCaller(sponsor)
	assertAbort(t, revive(func() { QueuePolicyCaps(cross(cur), id, "grants", 250000000, 200000000) }),
		"open holds on this team's earmark must finish before a cap change")
	RetirePolicy(cross(cur), id, "grants")

	if bv := GetBucket(id, "grants"); bv.Redeemable {
		t.Fatalf("bucket with open hold must not be redeemable: %+v", bv)
	}
	if dv := GetDonor(id, alice); len(dv.Stakes) != 1 || dv.Stakes[0].Estimate != 0 || dv.Stakes[0].Redeemable || dv.Stakes[0].ShareBps != 5000 {
		t.Fatalf("alice stake view while hold pending: %+v", dv)
	}
	testing.SetOriginCaller(alice)
	assertAbort(t, revive(func() { Redeem(cross(cur), id, "grants") }), "open holds must finish before an early exit")

	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	Approve(cross(cur), id, "grants", item)

	if bv := GetBucket(id, "grants"); !bv.Redeemable {
		t.Fatalf("retired bucket should be redeemable after hold resolves: %+v", bv)
	}
	if dv := GetDonor(id, alice); len(dv.Stakes) != 1 || dv.Stakes[0].Estimate != 50000000 || !dv.Stakes[0].Redeemable {
		t.Fatalf("alice stake view after approval: %+v", dv)
	}
	testing.SetOriginCaller(alice)
	if got := Redeem(cross(cur), id, "grants"); got != 50000000 {
		t.Fatalf("alice early exit got %d, want 50000000", got)
	}
	testing.SetOriginCaller(bob)
	if got := Redeem(cross(cur), id, "grants"); got != 50000000 {
		t.Fatalf("bob early exit got %d, want 50000000", got)
	}
	if bv := GetBucket(id, "grants"); bv.Balance.Available != 0 || bv.Balance.Reserved != 0 || bv.Contributed != 0 || bv.Donors != 0 {
		t.Fatalf("grants bucket not drained cleanly: %+v", bv)
	}

	// Path 2: same numbers redeemed at program close -> both get exactly 50,000,000.
	testing.SetOriginCaller(sponsor)
	id2 := CreateProgram(cross(cur), "Bank run close", "", 0, 100, 200, 50, 10)
	AddPolicy(cross(cur), id2, "grants", grantsPath, 200000000, 200000000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id2, "grants")

	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 100000)
	Open(cross(cur), id2)
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 100000000)
	Fund(cross(cur), id2, "grants")
	testing.SetOriginCaller(bob)
	prepareCoins(budget.Denom, 100000000)
	Fund(cross(cur), id2, "grants")
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	item2, _ := Reserve(cross(cur), id2, "grants", recipient, 100000000, 140, "Big grant")
	testing.SetOriginCaller(sponsor)
	RetirePolicy(cross(cur), id2, "grants")
	testing.SetOriginCaller(alice)
	assertAbort(t, revive(func() { Redeem(cross(cur), id2, "grants") }), "open holds must finish before an early exit")

	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	Approve(cross(cur), id2, "grants", item2)
	testing.SetOriginCaller(sponsor)
	CloseIssuance(cross(cur), id2)
	FinalizeClose(cross(cur), id2)

	testing.SetOriginCaller(alice)
	if got := Redeem(cross(cur), id2, "grants"); got != 50000000 {
		t.Fatalf("alice closed redeem got %d, want 50000000", got)
	}
	testing.SetOriginCaller(bob)
	if got := Redeem(cross(cur), id2, "grants"); got != 50000000 {
		t.Fatalf("bob closed redeem got %d, want 50000000", got)
	}
}

// Test (b): Repeated spend-to-floor and refill cycles never grow weights beyond total deposited
// and never overflow int64.
func TestRefillCyclesNoOverflow(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	attacker := chain.PackageAddress("attacker")
	recipient := chain.PackageAddress("recipient")

	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id := CreateProgram(cross(cur), "Refill cycles", "", 1000, 100, 200, 50, 0)
	AddPolicy(cross(cur), id, "grants", grantsPath, 2000000000, 200000000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")

	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 100000000)
	Open(cross(cur), id)
	testing.SetOriginCaller(attacker)
	prepareCoins(budget.Denom, 1)
	Fund(cross(cur), id, "")
	testing.SetOriginSend(nil)

	totalDeposited := int64(100000001)
	for cycle := 0; cycle < 10; cycle++ {
		gb := mustProgram(id).general
		spendAmt := gb.ledger.Available - 1000
		testing.SetRealm(testing.NewCodeRealm(grantsPath))
		item, _ := Reserve(cross(cur), id, "grants", recipient, spendAmt, 140, "Spend to floor")
		Approve(cross(cur), id, "grants", item)

		if gb.ledger.Available != 1000 || gb.backing() != 1000 {
			t.Fatalf("cycle %d did not reach floor: %+v", cycle, gb.ledger)
		}

		testing.SetOriginCaller(sponsor)
		prepareCoins(budget.Denom, 100000000)
		Fund(cross(cur), id, "")
		testing.SetOriginSend(nil)
		totalDeposited += 100000000

		if gb.backing() > gb.live {
			t.Fatalf("cycle %d broke B <= live: B=%d live=%d", cycle, gb.backing(), gb.live)
		}
		if gb.live > totalDeposited || gb.live != totalDeposited {
			t.Fatalf("cycle %d live exceeded deposits: live=%d deposited=%d", cycle, gb.live, totalDeposited)
		}
	}

	bv := GetBucket(id, "")
	if bv.Contributed != 1100000001 || bv.Balance.Available != 100001000 || bv.Balance.Claimable != 999999001 {
		t.Fatalf("unexpected bucket after 10 cycles: %+v", bv)
	}

	testing.SetOriginCaller(sponsor)
	CloseIssuance(cross(cur), id)
	FinalizeClose(cross(cur), id)
	testing.SetOriginCaller(attacker)
	if got := Redeem(cross(cur), id, ""); got != 0 {
		t.Fatalf("1-unit attacker got %d, want 0", got)
	}
	testing.SetOriginCaller(sponsor)
	if got := Redeem(cross(cur), id, ""); got != 100001000 {
		t.Fatalf("sponsor redeem got %d, want 100001000", got)
	}
}

// Test (c): QueuePolicyCaps refused while earmark has a hold; succeeds after FreezeLane and hold
// resolution; during exit window Reserve panics and CheckSpend reports exit_window; donors exit
// with equal percentages; after eta reservations work again.
func TestExitWindowBlocksReserveAndRequiresNoHolds(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	alice := chain.PackageAddress("alice")
	bob := chain.PackageAddress("bob")
	recipient := chain.PackageAddress("recipient")

	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id := CreateProgram(cross(cur), "Exit window rules", "", 0, 100, 300, 50, 10)
	AddPolicy(cross(cur), id, "grants", grantsPath, 500000, 500000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")

	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 100000)
	Open(cross(cur), id)
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 300000)
	Fund(cross(cur), id, "grants")
	testing.SetOriginCaller(bob)
	prepareCoins(budget.Denom, 100000)
	Fund(cross(cur), id, "grants")
	testing.SetOriginSend(nil)

	// Spend 100,000 of the 400,000 earmark so 300,000 (75%) remains free; then open an 80,000 hold.
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	spentItem, _ := Reserve(cross(cur), id, "grants", recipient, 100000, 140, "Completed grant")
	Approve(cross(cur), id, "grants", spentItem)
	holdItem, _ := Reserve(cross(cur), id, "grants", recipient, 80000, 140, "Pending hold")

	// QueuePolicyCaps refused while earmark has a hold.
	testing.SetOriginCaller(sponsor)
	assertAbort(t, revive(func() { QueuePolicyCaps(cross(cur), id, "grants", 600000, 600000) }),
		"open holds on this team's earmark must finish before a cap change")

	// Sponsor freezes lane to stop new holds; hold resolves via Reject; QueuePolicyCaps now succeeds.
	FreezeLane(cross(cur), id, "grants")
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	Reject(cross(cur), id, "grants", holdItem)

	testing.SetOriginCaller(sponsor)
	eta1 := QueuePolicyCaps(cross(cur), id, "grants", 600000, 600000)
	if eta1 != 110 {
		t.Fatalf("first cap queue eta got %d, want 110", eta1)
	}
	// While both frozen and in exit window, lane_frozen takes precedence over exit_window.
	if check := CheckSpend(id, "grants", 10000); check.Allowed || check.MaxAllowed != 0 || check.Shortfall != 10000 || check.BindingConstraint != "lane_frozen" {
		t.Fatalf("frozen must precede exit_window: %+v", check)
	}
	QueueUnfreezeLane(cross(cur), id, "grants")
	testing.SetHeight(110)
	ExecuteUnfreezeLane(cross(cur), id, "grants")

	// Open a fresh exit window on the unfrozen lane (height 110 -> eta 120).
	eta2 := QueuePolicyCaps(cross(cur), id, "grants", 700000, 700000)
	if eta2 != 120 {
		t.Fatalf("second cap queue eta got %d, want 120", eta2)
	}

	testing.SetHeight(115)
	if check := CheckSpend(id, "grants", 10000); check.Allowed || check.MaxAllowed != 0 || check.Shortfall != 10000 || check.BindingConstraint != "exit_window" {
		t.Fatalf("exit_window CheckSpend mismatch: %+v", check)
	}
	requireParts(t, Render(number(id)+"/check/grants/10000"), "FAIL", "exit window")
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	assertAbort(t, revive(func() { Reserve(cross(cur), id, "grants", recipient, 10000, 140, "Blocked") }),
		"lane is in its exit window")

	// Donors exit during the window with equal percentages (75% each: 225,000 and 75,000).
	if dv := GetDonor(id, alice); len(dv.Stakes) != 1 || dv.Stakes[0].ShareBps != 7500 || dv.Stakes[0].Estimate != 225000 || !dv.Stakes[0].Redeemable {
		t.Fatalf("alice exit-window view: %+v", dv)
	}
	if dv := GetDonor(id, bob); len(dv.Stakes) != 1 || dv.Stakes[0].ShareBps != 2500 || dv.Stakes[0].Estimate != 75000 || !dv.Stakes[0].Redeemable {
		t.Fatalf("bob exit-window view: %+v", dv)
	}
	testing.SetOriginCaller(alice)
	if got := Redeem(cross(cur), id, "grants"); got != 225000 {
		t.Fatalf("alice window exit got %d, want 225000", got)
	}
	testing.SetOriginCaller(bob)
	if got := Redeem(cross(cur), id, "grants"); got != 75000 {
		t.Fatalf("bob window exit got %d, want 75000", got)
	}

	// A ready change keeps the lane paused until someone executes it.
	testing.SetHeight(120)
	if check := CheckSpend(id, "grants", 10000); check.Allowed || check.BindingConstraint != "exit_window" {
		t.Fatalf("ready change must keep the lane paused: %+v", check)
	}
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	assertAbort(t, revive(func() { Reserve(cross(cur), id, "grants", recipient, 10000, 150, "Too early") }),
		"lane has a ready limit change; execute or cancel it first")
	requireParts(t, Render(number(id)+"/check/grants/10000"), "FAIL", "limit change is ready")
	testing.SetOriginCaller(sponsor)
	ExecutePolicyCaps(cross(cur), id, "grants")
	if check := CheckSpend(id, "grants", 10000); !check.Allowed {
		t.Fatalf("check after execution should allow spend: %+v", check)
	}
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	afterItem, _ := Reserve(cross(cur), id, "grants", recipient, 10000, 150, "After eta")
	if afterItem != 3 {
		t.Fatalf("post-eta reserve id got %d, want 3", afterItem)
	}
}

// Test (d): Earlier attacks re-asserted under contribution-weighted accounting:
// 1-unit depositor never gets more than put in; no orphaned hold can exist (exits blocked while held);
// fully spent bucket starts a new epoch and ignores stale stakes; defensive lapse, zero-payout, and
// pre-deposit overflow guards remain intact.
func TestAttacksAndSpentEpochUnderContributionModel(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	alice := chain.PackageAddress("alice")
	bob := chain.PackageAddress("bob")
	eve := chain.PackageAddress("eve")
	recipient := chain.PackageAddress("recipient")

	// (d1) 1-unit depositor never gets more than put in, even across holds and releases.
	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id1 := CreateProgram(cross(cur), "One-unit cap", "", 0, 100, 200, 50, 10)
	AddPolicy(cross(cur), id1, "grants", grantsPath, 2000000, 2000000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id1, "grants")

	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 100000)
	Open(cross(cur), id1)
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 1000000)
	Fund(cross(cur), id1, "grants")
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	hold1, _ := Reserve(cross(cur), id1, "grants", recipient, 900000, 105, "Held funds")

	testing.SetOriginCaller(eve)
	prepareCoins(budget.Denom, 1)
	Fund(cross(cur), id1, "grants")
	testing.SetOriginCaller(bob)
	prepareCoins(budget.Denom, 1000000)
	Fund(cross(cur), id1, "grants")
	testing.SetOriginSend(nil)

	// (d2) No orphaned hold can exist: retiring the lane still blocks exits until the hold finishes.
	testing.SetOriginCaller(sponsor)
	RetirePolicy(cross(cur), id1, "grants")
	testing.SetOriginCaller(alice)
	assertAbort(t, revive(func() { Redeem(cross(cur), id1, "grants") }), "open holds must finish before an early exit")
	testing.SetOriginCaller(eve)
	assertAbort(t, revive(func() { Redeem(cross(cur), id1, "grants") }), "open holds must finish before an early exit")

	// Hold expires at block 105; Eve recovers at most 1, Alice 1,000,000, Bob 1,000,000.
	testing.SetHeight(105)
	testing.SetOriginCaller(eve)
	Expire(cross(cur), id1, "grants", hold1)
	if got := Redeem(cross(cur), id1, "grants"); got != 1 {
		t.Fatalf("1-unit depositor eve got %d, want 1", got)
	}
	testing.SetOriginCaller(alice)
	if got := Redeem(cross(cur), id1, "grants"); got != 1000000 {
		t.Fatalf("alice got %d, want 1000000", got)
	}
	testing.SetOriginCaller(bob)
	if got := Redeem(cross(cur), id1, "grants"); got != 1000000 {
		t.Fatalf("bob got %d, want 1000000", got)
	}

	// Donor receipt page omits misleading "Your pro-rata spent" column.
	receipt := Render(number(id1) + "/donor/" + string(alice))
	requireParts(t, receipt, "Donor Receipt", "Bucket paid out", "Redeemable estimate", "Redeemed")
	if strings.Contains(receipt, "Your pro-rata spent") {
		t.Fatalf("donor receipt must not include 'Your pro-rata spent': %s", receipt)
	}

	// (d3) Fully spent bucket (B == 0) starts a new epoch on the next deposit; old stakes are ignored.
	testing.SetOriginCaller(sponsor)
	testing.SetHeight(200)
	id2 := CreateProgram(cross(cur), "Spent epoch", "", 0, 100, 200, 50, 0)
	AddPolicy(cross(cur), id2, "grants", grantsPath, 2000, 2000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id2, "grants")

	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 100)
	Open(cross(cur), id2)
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 500)
	Fund(cross(cur), id2, "grants")
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	spent, _ := Reserve(cross(cur), id2, "grants", recipient, 500, 240, "Spend all")
	Approve(cross(cur), id2, "grants", spent)

	testing.SetOriginCaller(bob)
	prepareCoins(budget.Denom, 300)
	Fund(cross(cur), id2, "grants")
	testing.SetOriginSend(nil)

	if bv := GetBucket(id2, "grants"); bv.Contributed != 300 || bv.Donors != 1 {
		t.Fatalf("new epoch bucket view should ignore stale donors: %+v", bv)
	}
	if dv := GetDonor(id2, alice); len(dv.Stakes) != 0 {
		t.Fatalf("GetDonor must ignore stale-epoch stakes: %+v", dv)
	}
	if dv := GetDonor(id2, bob); len(dv.Stakes) != 1 || dv.Stakes[0].Contributed != 300 || dv.Stakes[0].ShareBps != 10000 {
		t.Fatalf("bob new-epoch donor view: %+v", dv)
	}
	entries := ListDonors(id2, "grants", 0, 20)
	if len(entries) != 2 {
		t.Fatalf("expected 2 historical donors in list, got %+v", entries)
	}
	for _, e := range entries {
		if e.Donor == alice && e.Contributed != 0 {
			t.Fatalf("DonorEntryView must ignore stale-epoch stake for alice: %+v", e)
		}
		if e.Donor == bob && e.Contributed != 300 {
			t.Fatalf("DonorEntryView mismatch for bob: %+v", e)
		}
	}

	testing.SetOriginCaller(sponsor)
	CloseIssuance(cross(cur), id2)
	FinalizeClose(cross(cur), id2)
	testing.SetOriginCaller(alice)
	assertAbort(t, revive(func() { Redeem(cross(cur), id2, "grants") }), "no contribution to redeem")
	testing.SetOriginCaller(bob)
	if got := Redeem(cross(cur), id2, "grants"); got != 300 {
		t.Fatalf("bob new-epoch redeem got %d, want 300", got)
	}

	// Re-contributing after an epoch bump overwrites the old-epoch entry cleanly.
	testing.SetOriginCaller(sponsor)
	id3 := CreateProgram(cross(cur), "Stale overwrite", "", 0, 100, 200, 50, 0)
	AddPolicy(cross(cur), id3, "grants", grantsPath, 2000, 2000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id3, "grants")
	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 100)
	Open(cross(cur), id3)
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 500)
	Fund(cross(cur), id3, "grants")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	s3, _ := Reserve(cross(cur), id3, "grants", recipient, 500, 240, "Spend all")
	Approve(cross(cur), id3, "grants", s3)
	testing.SetOriginCaller(bob)
	prepareCoins(budget.Denom, 300)
	Fund(cross(cur), id3, "grants")
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 200)
	Fund(cross(cur), id3, "grants")
	testing.SetOriginSend(nil)
	if bv := GetBucket(id3, "grants"); bv.Contributed != 500 || bv.Donors != 2 {
		t.Fatalf("re-contributing after epoch bump mismatch: %+v", bv)
	}
	testing.SetOriginCaller(sponsor)
	CloseIssuance(cross(cur), id3)
	FinalizeClose(cross(cur), id3)
	testing.SetOriginCaller(alice)
	if got := Redeem(cross(cur), id3, "grants"); got != 200 {
		t.Fatalf("alice overwritten epoch-1 redeem got %d, want 200", got)
	}
	testing.SetOriginCaller(bob)
	if got := Redeem(cross(cur), id3, "grants"); got != 300 {
		t.Fatalf("bob epoch-1 redeem got %d, want 300", got)
	}

	// (d4) Defensive lapse (1:1 sponsor contribution in general) and zero-payout / pre-deposit overflow guards.
	testing.SetOriginCaller(sponsor)
	id4 := CreateProgram(cross(cur), "Defensive lapse", "", 0, 100, 200, 50, 0)
	AddPolicy(cross(cur), id4, "grants", grantsPath, 1000, 1000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id4, "grants")
	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 100)
	Open(cross(cur), id4)
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 150)
	Fund(cross(cur), id4, "grants")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	lapseItem, _ := Reserve(cross(cur), id4, "grants", recipient, 150, 240, "Defensive lapse")
	testing.SetOriginCaller(eve)
	prepareCoins(budget.Denom, 1000)
	Fund(cross(cur), id4, "")
	testing.SetOriginSend(nil)
	eb4 := mustProgram(id4).rule("grants").earmark
	eb4.stakes = avl.NewTree()
	eb4.live = 0
	eb4.liveDonors = 0
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	Reject(cross(cur), id4, "grants", lapseItem)
	if sv := GetDonor(id4, sponsor); len(sv.Stakes) != 1 || sv.Stakes[0].Contributed != 250 ||
		sv.Stakes[0].ShareBps != 2000 || sv.Stakes[0].Estimate != 0 || sv.Stakes[0].Redeemable {
		t.Fatalf("unexpected active sponsor view after defensive lapse: %+v", sv)
	}
	testing.SetOriginCaller(sponsor)
	CloseIssuance(cross(cur), id4)
	FinalizeClose(cross(cur), id4)
	testing.SetOriginCaller(eve)
	if got := Redeem(cross(cur), id4, ""); got != 1000 {
		t.Fatalf("eve captured lapsed money: got %d, want 1000", got)
	}
	testing.SetOriginCaller(sponsor)
	if got := Redeem(cross(cur), id4, ""); got != 250 {
		t.Fatalf("sponsor did not receive lapsed money: got %d, want 250", got)
	}

	// Zero-payout guards: retired with 0 available panics "nothing to redeem right now";
	// closed with 0 refundPool panics "no funds left to redeem"; stakes stay intact.
	testing.SetOriginCaller(sponsor)
	id5 := CreateProgram(cross(cur), "Zero payout guards", "", 0, 100, 200, 50, 0)
	AddPolicy(cross(cur), id5, "grants", grantsPath, 100, 100, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id5, "grants")
	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 50)
	Open(cross(cur), id5)
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 50)
	Fund(cross(cur), id5, "grants")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	g5, _ := Reserve(cross(cur), id5, "grants", recipient, 100, 240, "Spend all")
	Approve(cross(cur), id5, "grants", g5)
	testing.SetOriginCaller(sponsor)
	RetirePolicy(cross(cur), id5, "grants")
	if bv := GetBucket(id5, "grants"); bv.Redeemable {
		t.Fatalf("retired bucket with 0 available must not be redeemable: %+v", bv)
	}
	testing.SetOriginCaller(alice)
	assertAbort(t, revive(func() { Redeem(cross(cur), id5, "grants") }), "nothing to redeem right now")
	if dv := GetDonor(id5, alice); len(dv.Stakes) != 1 || dv.Stakes[0].Contributed != 50 {
		t.Fatalf("failed early zero-payout redeem mutated stake: %+v", dv)
	}
	testing.SetOriginCaller(sponsor)
	CloseIssuance(cross(cur), id5)
	FinalizeClose(cross(cur), id5)
	if bv := GetBucket(id5, ""); bv.Redeemable {
		t.Fatalf("closed bucket with 0 refundPool must not be redeemable: %+v", bv)
	}
	assertAbort(t, revive(func() { Redeem(cross(cur), id5, "") }), "no funds left to redeem")
	if dv := GetDonor(id5, sponsor); len(dv.Stakes) != 1 || dv.Stakes[0].Contributed != 50 || dv.Stakes[0].Redeemable {
		t.Fatalf("failed closed zero-pool redeem mutated stake: %+v", dv)
	}

	// Pre-deposit overflow check runs BEFORE moving coins (FundFromBanker) or tokens (FundToken).
	testing.SetOriginCaller(sponsor)
	id6 := CreateProgram(cross(cur), "Pre-deposit overflow", "", 0, 100, 200, 50, 0)
	AddPolicy(cross(cur), id6, "grants", grantsPath, 1000, 1000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id6, "grants")
	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 100)
	Open(cross(cur), id6)
	testing.SetOriginSend(nil)

	callerRealm := testing.NewCodeRealm("gno.land/r/demo/banker_funder/v1")
	testing.IssueCoins(callerRealm.Address(), chain.Coins{{Denom: budget.Denom, Amount: 500}})
	cashBefore, owedBefore := GetTreasuryBalance()
	testing.SetRealm(callerRealm)
	fromB := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	assertAbort(t, revive(func() { FundFromBanker(cross(cur), id6, "", fromB, (1<<63-1)-50) }), "amount or height overflow")
	cashAfter, owedAfter := GetTreasuryBalance()
	if cashAfter != cashBefore || owedAfter != owedBefore {
		t.Fatalf("refused FundFromBanker leaked coins: before=(%d,%d) after=(%d,%d)", cashBefore, owedBefore, cashAfter, owedAfter)
	}

	tokRealm := testing.NewCodeRealm("gno.land/r/demo/predeposit_tok/v1")
	testing.SetRealm(tokRealm)
	tok, tokLedger := grc20.NewToken("PreDeposit", "PDP", 2, 0, cur)
	tokKey := TokenKey(tok)
	RegisterToken(cross(cur), tokKey, tok)
	tokLedger.Mint(sponsor, 1000)
	tokLedger.Mint(alice, 1000)
	tokAsset := budget.GRC20Prefix + tokKey

	testing.SetOriginCaller(sponsor)
	id7 := CreateProgram(cross(cur), "Token pre-deposit", tokAsset, 0, 100, 200, 50, 0)
	AddPolicy(cross(cur), id7, "grants", grantsPath, 1000, 1000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id7, "grants")
	treasuryAddr := chain.PackageAddress(realmPath)
	testing.SetOriginCaller(sponsor)
	if err := tokLedger.Approve(sponsor, treasuryAddr, 100); err != nil {
		t.Fatalf("approve sponsor: %v", err)
	}
	OpenToken(cross(cur), id7, 100)
	testing.SetOriginCaller(alice)
	if err := tokLedger.Approve(alice, treasuryAddr, 1000); err != nil {
		t.Fatalf("approve alice: %v", err)
	}
	tokCashBefore, tokOwedBefore := GetTreasuryAssetBalance(tokAsset)
	assertAbort(t, revive(func() { FundToken(cross(cur), id7, "", (1<<63-1)-50) }), "amount or height overflow")
	tokCashAfter, tokOwedAfter := GetTreasuryAssetBalance(tokAsset)
	if tokCashAfter != tokCashBefore || tokOwedAfter != tokOwedBefore || tok.BalanceOf(alice) != 1000 {
		t.Fatalf("refused FundToken moved tokens: before=(%d,%d) after=(%d,%d) alice=%d",
			tokCashBefore, tokOwedBefore, tokCashAfter, tokOwedAfter, tok.BalanceOf(alice))
	}
}

// Test (e): Three-donor contribution-weighted close — same percentage back for everyone,
// and last redeemer receives the exact remainder.
func TestThreeDonorContributionWeightedClose(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	alice := chain.PackageAddress("alice")
	bob := chain.PackageAddress("bob")
	carol := chain.PackageAddress("carol")
	recipient := chain.PackageAddress("recipient")

	// Exact percentage case: 500,000 + 300,000 + 200,000 = 1,000,000; 250,000 spent -> 75% back each.
	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id := CreateProgram(cross(cur), "Three donors exact", "", 0, 100, 200, 50, 0)
	AddPolicy(cross(cur), id, "grants", grantsPath, 1000000, 1000000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")

	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 100000)
	Open(cross(cur), id)
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 500000)
	Fund(cross(cur), id, "grants")
	testing.SetOriginCaller(bob)
	prepareCoins(budget.Denom, 300000)
	Fund(cross(cur), id, "grants")
	testing.SetOriginCaller(carol)
	prepareCoins(budget.Denom, 200000)
	Fund(cross(cur), id, "grants")
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	item, _ := Reserve(cross(cur), id, "grants", recipient, 250000, 140, "Quarter spent")
	Approve(cross(cur), id, "grants", item)

	testing.SetOriginCaller(sponsor)
	CloseIssuance(cross(cur), id)
	FinalizeClose(cross(cur), id)

	testing.SetOriginCaller(alice)
	gotAlice := Redeem(cross(cur), id, "grants")
	testing.SetOriginCaller(bob)
	gotBob := Redeem(cross(cur), id, "grants")
	testing.SetOriginCaller(carol)
	gotCarol := Redeem(cross(cur), id, "grants")
	if gotAlice != 375000 || gotBob != 225000 || gotCarol != 150000 {
		t.Fatalf("three-donor 75%% close got (%d, %d, %d), want (375000, 225000, 150000)", gotAlice, gotBob, gotCarol)
	}

	// Remainder case: 100 + 100 + 100 = 300; 100 spent -> 200 pool pays 66, 67, 67 (exact sum 200).
	testing.SetOriginCaller(sponsor)
	id2 := CreateProgram(cross(cur), "Three donors remainder", "", 0, 100, 200, 50, 0)
	AddPolicy(cross(cur), id2, "grants", grantsPath, 1000, 1000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id2, "grants")

	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 100)
	Open(cross(cur), id2)
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 100)
	Fund(cross(cur), id2, "grants")
	testing.SetOriginCaller(bob)
	prepareCoins(budget.Denom, 100)
	Fund(cross(cur), id2, "grants")
	testing.SetOriginCaller(carol)
	prepareCoins(budget.Denom, 100)
	Fund(cross(cur), id2, "grants")
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	item2, _ := Reserve(cross(cur), id2, "grants", recipient, 100, 140, "One third spent")
	Approve(cross(cur), id2, "grants", item2)

	testing.SetOriginCaller(sponsor)
	CloseIssuance(cross(cur), id2)
	FinalizeClose(cross(cur), id2)

	testing.SetOriginCaller(alice)
	r1 := Redeem(cross(cur), id2, "grants")
	testing.SetOriginCaller(bob)
	r2 := Redeem(cross(cur), id2, "grants")
	testing.SetOriginCaller(carol)
	r3 := Redeem(cross(cur), id2, "grants")
	if r1 != 66 || r2 != 67 || r3 != 67 || r1+r2+r3 != 200 {
		t.Fatalf("three-donor remainder close got (%d, %d, %d) sum=%d, want (66, 67, 67) sum=200", r1, r2, r3, r1+r2+r3)
	}
	if bv := GetBucket(id2, "grants"); bv.Balance.Claimable != 100 || bv.Balance.Paid != 200 || bv.Contributed != 0 || bv.Donors != 0 {
		t.Fatalf("remainder close bucket state: %+v", bv)
	}
}

func prepareCoins(denom string, amount int64) {
	coins := chain.Coins{{Denom: denom, Amount: amount}}
	testing.IssueCoins(chain.PackageAddress(realmPath), coins)
	testing.SetOriginSend(coins)
}

func assertAbort(t *testing.T, got any, want string) {
	t.Helper()
	if got != want {
		t.Errorf("abort got %v, want %q", got, want)
	}
}

func assertPanic(t *testing.T, want string, run func()) {
	defer func() { assertAbort(t, recover(), want) }()
	run()
}

func requireParts(t *testing.T, page string, parts ...string) {
	t.Helper()
	for _, part := range parts {
		if !strings.Contains(page, part) {
			t.Errorf("render missing %q", part)
		}
	}
}

// TestReadyCapChangeKeepsLanePaused covers the adversarial review finding where a
// matured but unexecuted QueuePolicyCaps let the lane run under its old caps, take new
// earmarked deposits, and then raise its caps in the same block as a deposit. A queued
// change now pauses the lane until it is executed or canceled: no new holds, no new
// earmarked deposits, and the exit window stays open.
func TestReadyCapChangeKeepsLanePaused(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("review_sponsor_1")
	alice := chain.PackageAddress("review_alice_1")
	recipient := chain.PackageAddress("review_recipient_1")

	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id := CreateProgram(cross(cur), "Ready cap change", "", 0, 1000, 5000, 200, 10)
	AddPolicy(cross(cur), id, "grants", grantsPath, 100, 100, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")

	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 1000)
	Open(cross(cur), id)
	testing.SetOriginSend(nil)

	eta := QueuePolicyCaps(cross(cur), id, "grants", 10000000, 10000000)
	if eta != 110 {
		t.Fatalf("eta got %d, want 110", eta)
	}

	// Long after eta, the change is ready but not applied. The lane stays paused.
	testing.SetHeight(500)
	if check := CheckSpend(id, "grants", 100); check.Allowed || check.BindingConstraint != "exit_window" {
		t.Fatalf("ready change must pause spending: %+v", check)
	}
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	assertAbort(t, revive(func() { Reserve(cross(cur), id, "grants", recipient, 100, 600, "Old caps") }),
		"lane has a ready limit change; execute or cancel it first")
	earmarkPage := Render(number(id) + "/earmark/grants")
	requireParts(t, earmarkPage, "A limit change is queued for this team", "executable from block 110")
	if strings.Contains(earmarkPage, "func=Fund") {
		t.Fatalf("earmark page must not offer a deposit while a change is queued: %s", earmarkPage)
	}
	requireParts(t, Render(number(id)), "exit window open until the ready limit change runs")

	// Alice cannot earmark money into the lane until the change is applied.
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 1000000)
	assertAbort(t, revive(func() { Fund(cross(cur), id, "grants") }),
		"this team has a queued limit change; deposit after it is applied or canceled")
	testing.SetOriginSend(nil)

	// Once anyone executes it, the new caps are live and visible before Alice deposits.
	ExecutePolicyCaps(cross(cur), id, "grants")
	if policy := GetProgram(id).Policies[0]; policy.ItemCap != 10000000 || policy.PendingCapsETA != 0 {
		t.Fatalf("caps must be applied: %+v", policy)
	}
	prepareCoins(budget.Denom, 1000)
	Fund(cross(cur), id, "grants")
	testing.SetOriginSend(nil)
	if check := CheckSpend(id, "grants", 1000); !check.Allowed {
		t.Fatalf("lane must spend under the applied caps: %+v", check)
	}
}

// TestPooledLeftoversWhileBucketIsBacked documents a deliberate trade-off of
// contribution-weighted accounting, raised by the adversarial review. While a bucket
// still holds any money (B > 0), a new deposit joins the same pool, so leftovers are
// split by contribution, including contributions that were already spent. A one-unit
// top-up before Approve keeps B above zero and prevents the fresh epoch. The app shows
// the backing ratio and a refund preview before a deposit so donors see this.
func TestPooledLeftoversWhileBucketIsBacked(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("review_sponsor_2")
	alice := chain.PackageAddress("review_alice_2")
	bob := chain.PackageAddress("review_bob_2")
	recipient := chain.PackageAddress("review_recipient_2")

	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id := CreateProgram(cross(cur), "Epoch pin", "", 0, 100, 500, 50, 10)
	AddPolicy(cross(cur), id, "grants", grantsPath, 2000000, 2000000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")

	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 1000)
	Open(cross(cur), id)

	// Alice deposits 1,000,000 into "grants".
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 1000000)
	Fund(cross(cur), id, "grants")
	testing.SetOriginSend(nil)

	// Policy reserves all 1,000,000 (Available=0, Reserved=1,000,000).
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	holdID, _ := Reserve(cross(cur), id, "grants", recipient, 1000000, 140, "Spend all")

	// Before Approve, Alice drops 1 ugnot into "grants". Because B = 1,000,000 != 0,
	// no epoch reset occurs; Alice's weight becomes 1,000,001 and Available becomes 1.
	testing.SetOriginCaller(alice)
	prepareCoins(budget.Denom, 1)
	Fund(cross(cur), id, "grants")
	testing.SetOriginSend(nil)

	// Approve spends the 1,000,000 hold. B lands at 1 instead of 0.
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	Approve(cross(cur), id, "grants", holdID)

	// Later, Bob tops up 100,000 into "grants". Because B == 1 != 0, epoch does NOT reset.
	testing.SetOriginCaller(bob)
	prepareCoins(budget.Denom, 100000)
	Fund(cross(cur), id, "grants")
	testing.SetOriginSend(nil)

	// Lane retires (or enters an exit window / program closes).
	testing.SetOriginCaller(sponsor)
	RetirePolicy(cross(cur), id, "grants")

	testing.SetOriginCaller(alice)
	gotAlice := Redeem(cross(cur), id, "grants")
	testing.SetOriginCaller(bob)
	gotBob := Redeem(cross(cur), id, "grants")

	// Leftovers split by contribution: 1,000,001 of 1,100,001 for Alice.
	if gotAlice != 90910 || gotBob != 9091 {
		t.Fatalf("unexpected payouts: alice=%d bob=%d, want (90910, 9091)", gotAlice, gotBob)
	}
}

// TestBucketRedeemableMeansWindowOpen documents that BucketView.Redeemable is an O(1)
// bucket-level flag: the exit window is open and money is free. Per-donor eligibility is
// StakeView.Redeemable, which can be false when a donor's share rounds down to zero.
// Dust like this stays in the bucket and is paid out exactly at FinalizeClose.
func TestBucketRedeemableMeansWindowOpen(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("review_sponsor_3")
	d1 := chain.PackageAddress("review_d1")
	d2 := chain.PackageAddress("review_d2")
	d3 := chain.PackageAddress("review_d3")
	recipient := chain.PackageAddress("review_recipient_3")

	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	id := CreateProgram(cross(cur), "Dust early exit", "", 0, 100, 500, 50, 10)
	AddPolicy(cross(cur), id, "grants", grantsPath, 100, 100, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")

	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 100)
	Open(cross(cur), id)

	for _, d := range []address{d1, d2, d3} {
		testing.SetOriginCaller(d)
		prepareCoins(budget.Denom, 1)
		Fund(cross(cur), id, "grants")
	}
	testing.SetOriginSend(nil)

	// Spend 1 of 3 ugnot (Available=2, live=3), then retire lane.
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	itemID, _ := Reserve(cross(cur), id, "grants", recipient, 1, 140, "Spend 1")
	Approve(cross(cur), id, "grants", itemID)

	testing.SetOriginCaller(sponsor)
	RetirePolicy(cross(cur), id, "grants")

	// The bucket window is open, so the bucket is redeemable.
	bv := GetBucket(id, "grants")
	if !bv.Redeemable || bv.Balance.Available != 2 || bv.Contributed != 3 {
		t.Fatalf("unexpected bucket view: %+v", bv)
	}
	requireParts(t, Render(number(id)+"/earmark/grants"), "$help&func=Redeem")

	// Each donor's share of 2 across 3 contributions rounds down to zero.
	for _, d := range []address{d1, d2, d3} {
		dv := GetDonor(id, d)
		if len(dv.Stakes) != 1 || dv.Stakes[0].Redeemable || dv.Stakes[0].Estimate != 0 {
			t.Fatalf("unexpected donor view for %s: %+v", d, dv)
		}
		testing.SetOriginCaller(d)
		assertAbort(t, revive(func() { Redeem(cross(cur), id, "grants") }), "nothing to redeem right now")
	}
}

func TestRegistryTokensAndDonorPageAddresses(cur realm, t *testing.T) {
	sponsor, observer := chain.PackageAddress("sponsor"), chain.PackageAddress("observer")
	testing.SetHeight(100)

	// A token listed in grc20reg binds under its canonical key; anyone may bind it.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/registry_credits/v1"))
	tok, _ := grc20.NewToken("Registry Credits", "RCRED", 2, 0, cur)
	regKey := grc20reg.Register(cross(cur), tok, "")
	if regKey != "gno.land/r/demo/registry_credits/v1.RCRED" {
		t.Fatalf("unexpected registry key %q", regKey)
	}
	testing.SetOriginCaller(observer)
	assertAbort(t, revive(func() { RegisterFromRegistry(cross(cur), "gno.land/r/demo/missing/v1.NOPE") }),
		"token is not listed in grc20reg")
	key := RegisterFromRegistry(cross(cur), regKey)
	if key != TokenKey(tok) || GetRegisteredToken(key) != tok {
		t.Fatalf("registry token bound under %q, want %q", key, TokenKey(tok))
	}
	if again := RegisterFromRegistry(cross(cur), regKey); again != key {
		t.Fatalf("binding twice returned %q", again)
	}

	// A token its realm already registered directly resolves to the same key.
	direct := testing.NewCodeRealm("gno.land/r/demo/direct_credits/v1")
	testing.SetRealm(direct)
	directTok, _ := grc20.NewToken("Direct Credits", "DCRED", 0, 0, cur)
	directKey := TokenKey(directTok)
	RegisterToken(cross(cur), directKey, directTok)
	directReg := grc20reg.Register(cross(cur), directTok, "")
	testing.SetOriginCaller(observer)
	if got := RegisterFromRegistry(cross(cur), directReg); got != directKey {
		t.Fatalf("directly registered token resolved to %q, want %q", got, directKey)
	}

	// The registry token works as a fund asset.
	testing.SetOriginCaller(sponsor)
	tokenFund := CreateProgram(cross(cur), "Registry fund", budget.GRC20Prefix+key, 0, 100, 200, 50, 0)
	if view := GetProgram(tokenFund); view.Asset != budget.GRC20Prefix+key || view.AssetSymbol != "RCRED" || view.AssetDecimals != 2 {
		t.Fatalf("unexpected registry token fund: %+v", view)
	}

	// Donor pages validate addresses without revive(), which gno.land only enables in tests.
	id := CreateProgram(cross(cur), "Receipts", "", 0, 100, 200, 50, 0)
	AddPolicy(cross(cur), id, "grants", grantsPath, 1000, 1000, false)
	testing.SetRealm(testing.NewCodeRealm(grantsPath))
	RegisterPolicy(cross(cur), id, "grants")
	testing.SetOriginCaller(sponsor)
	prepareCoins(budget.Denom, 1000)
	Open(cross(cur), id)
	testing.SetOriginSend(nil)
	requireParts(t, Render(number(id)+"/donor/"+string(sponsor)), "Donor Receipt", "General")
	requireParts(t, Render(number(id)+"/donor/"+string(observer)), "no recorded contributions")
	for _, bad := range []string{"g1bad", strings.ToUpper(string(sponsor)), string(sponsor) + "q",
		"g1" + strings.Repeat("q", 38)} {
		requireParts(t, Render(number(id)+"/donor/"+bad), "Invalid Gno address.")
		if isValidAddress(address(bad)) {
			t.Errorf("%q must not be a valid address", bad)
		}
	}
	if !isValidAddress(sponsor) || !isValidAddress(observer) {
		t.Fatal("package addresses are valid")
	}
}
