package magnacoda_v4r2

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

func feeBal(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

func feeRealmBal() int64 {
	return feeBal(chain.PackageAddress(pkgPath))
}

func feeCall(cur realm, caller address, action string, bps int64, addr address) {
	testing.SetRealm(testing.NewUserRealm(caller))
	testing.SetOriginCaller(caller)
	testing.SetOriginSend(nil)
	switch action {
	case "rate":
		SetFeeRate(cross(cur), bps)
	case "recipient":
		SetFeeRecipient(cross(cur), addr)
	case "propose":
		ProposeFeeAdmin(cross(cur), addr)
	case "accept":
		AcceptFeeAdmin(cross(cur))
	case "cancel":
		CancelFeeAdminTransfer(cross(cur))
	default:
		panic("unknown fee test action")
	}
}

func setFee(cur realm, bps int64) {
	feeCall(cur, feeAdmin, "rate", bps, "")
}

func feeSetup(cur realm) {
	reset()
	uassertNoRealmFunds()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
}

func uassertNoRealmFunds() {
	if feeRealmBal() != 0 {
		panic("test started with funds in the realm")
	}
}

func feeJob(cur realm, hashed bool, budget, amount int64, acceptIt bool) int {
	var id int
	if hashed {
		id = postHash(cur, alice, "Hash research job", "Reveal the expected research result.", "research", budget, sha256Hex(knownPhrase), 60)
	} else {
		id = postWithin(cur, alice, "Research job", "Write a one-page research summary.", "research", budget, 60)
	}
	bidID := bid(cur, carol, id, amount, "ready")
	if acceptIt {
		accept(cur, alice, id, bidID)
	}
	return id
}

func feeFinish(cur realm, id int) {
	if mustGetTask(id).CommitHash != "" {
		reveal(cur, carol, id, knownPhrase)
	} else {
		complete(cur, carol, id)
		approve(cur, alice, id)
	}
}

func TestFeeDefaultsAndLimits(cur realm, t *testing.T) {
	feeSetup(cur)
	uassert.Equal(t, int64(0), FeeRateBps())
	uassert.Equal(t, int64(250), MaxFeeRateBps())
	want := address("g18s2v56yzt03kcp782vgxmdewa96fpavwcm66rp")
	uassert.True(t, want.IsValid())
	uassert.Equal(t, want, FeeAdmin())
	uassert.Equal(t, want, FeeRecipient())
	uassert.Equal(t, address(""), PendingFeeAdmin())

	for _, bps := range []int64{0, 1, 100, 249, 250, 0} {
		setFee(cur, bps)
		uassert.Equal(t, bps, FeeRateBps())
	}
	setFee(cur, 200)
	for _, bps := range []int64{-1, -250, 251, 10000, 9223372036854775807} {
		urequire.AbortsWithMessage(t, cur, "fee rate must be between 0 and 250 basis points", func() {
			setFee(cur, bps)
		})
		uassert.Equal(t, int64(200), FeeRateBps())
	}
	js := FeeJSON()
	uassert.True(t, strings.Contains(js, `"feeRateBps":200,`), js)
	uassert.True(t, strings.Contains(js, `"maxFeeRateBps":250,`), js)
}

func TestFeeOnlyAdminDirectCalls(cur realm, t *testing.T) {
	feeSetup(cur)
	setFee(cur, 100)
	id := feeJob(cur, false, 2000000, 1500000, true)
	feeCall(cur, feeAdmin, "propose", 0, dave)

	deployer := address("g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3")
	for _, outsider := range []address{alice, carol, dave, deployer} {
		for _, action := range []string{"rate", "recipient", "propose", "cancel"} {
			urequire.AbortsWithMessage(t, cur, "only the fee admin can do this", func() {
				feeCall(cur, outsider, action, 250, eve)
			})
		}
	}
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/intermediary"))
	urequire.AbortsWithMessage(t, cur, "only a direct user call is accepted", func() {
		testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/intermediary"))
		SetFeeRate(cross(cur), 250)
	})
	testing.SetRealm(testing.NewUserRealm(feeAdmin))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	urequire.AbortsWithMessage(t, cur, "fee administration does not accept coins", func() {
		testing.SetRealm(testing.NewUserRealm(feeAdmin))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		SetFeeRate(cross(cur), 250)
	})
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/intermediary"))
	urequire.AbortsWithMessage(t, cur, "only a direct user call is accepted", func() {
		testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/intermediary"))
		SetFeeRecipient(cross(cur), eve)
	})
	testing.SetRealm(testing.NewUserRealm(feeAdmin))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	urequire.AbortsWithMessage(t, cur, "fee administration does not accept coins", func() {
		testing.SetRealm(testing.NewUserRealm(feeAdmin))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		SetFeeRecipient(cross(cur), eve)
	})
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/intermediary"))
	urequire.AbortsWithMessage(t, cur, "only a direct user call is accepted", func() {
		testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/intermediary"))
		ProposeFeeAdmin(cross(cur), eve)
	})
	testing.SetRealm(testing.NewUserRealm(feeAdmin))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	urequire.AbortsWithMessage(t, cur, "fee administration does not accept coins", func() {
		testing.SetRealm(testing.NewUserRealm(feeAdmin))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		ProposeFeeAdmin(cross(cur), eve)
	})
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/intermediary"))
	urequire.AbortsWithMessage(t, cur, "only a direct user call is accepted", func() {
		testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/intermediary"))
		CancelFeeAdminTransfer(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(feeAdmin))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	urequire.AbortsWithMessage(t, cur, "fee administration does not accept coins", func() {
		testing.SetRealm(testing.NewUserRealm(feeAdmin))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		CancelFeeAdminTransfer(cross(cur))
	})
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/intermediary"))
	urequire.AbortsWithMessage(t, cur, "only a direct user call is accepted", func() {
		testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/intermediary"))
		AcceptFeeAdmin(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(dave))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	urequire.AbortsWithMessage(t, cur, "fee administration does not accept coins", func() {
		testing.SetRealm(testing.NewUserRealm(dave))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		AcceptFeeAdmin(cross(cur))
	})
	testing.SetOriginSend(nil)

	uassert.Equal(t, int64(100), FeeRateBps())
	uassert.Equal(t, initialFeeOwner, FeeRecipient())
	uassert.Equal(t, initialFeeOwner, FeeAdmin())
	uassert.Equal(t, dave, PendingFeeAdmin())

	// The fee admin has no special right to settle or refund escrow.
	urequire.AbortsWithMessage(t, cur, "only the task poster can cancel this task", func() {
		cancel(cur, feeAdmin, id)
	})
	urequire.AbortsWithMessage(t, cur, "only the winning agent can mark this task complete", func() {
		complete(cur, feeAdmin, id)
	})
	open := feeJob(cur, false, 1000000, 500000, false)
	urequire.AbortsWithMessage(t, cur, "only the task poster can cancel this task", func() {
		cancel(cur, feeAdmin, open)
	})
	uassert.Equal(t, int64(3000000), feeRealmBal())

	feeFinish(cur, id)
	cancel(cur, alice, open)
	uassert.Equal(t, int64(0), feeRealmBal())
}

func TestFeeAddressValidationAndTransfer(cur realm, t *testing.T) {
	feeSetup(cur)
	realmAddr := chain.PackageAddress(pkgPath)

	for _, bad := range []address{"", "invalid", "g18s2v56yzt03kcp782vgxmdewa96fpavwcm66rq"} {
		urequire.AbortsWithMessage(t, cur, "invalid fee recipient address", func() {
			feeCall(cur, feeAdmin, "recipient", 0, bad)
		})
		urequire.AbortsWithMessage(t, cur, "invalid fee admin address", func() {
			feeCall(cur, feeAdmin, "propose", 0, bad)
		})
	}
	urequire.AbortsWithMessage(t, cur, "fee recipient cannot be this realm", func() {
		feeCall(cur, feeAdmin, "recipient", 0, realmAddr)
	})
	urequire.AbortsWithMessage(t, cur, "fee admin cannot be this realm", func() {
		feeCall(cur, feeAdmin, "propose", 0, realmAddr)
	})
	urequire.AbortsWithMessage(t, cur, "that address is already the fee admin", func() {
		feeCall(cur, feeAdmin, "propose", 0, feeAdmin)
	})
	urequire.AbortsWithMessage(t, cur, "only the pending fee admin can accept", func() {
		feeCall(cur, dave, "accept", 0, "")
	})
	urequire.AbortsWithMessage(t, cur, "no pending fee admin transfer", func() {
		feeCall(cur, feeAdmin, "cancel", 0, "")
	})

	feeCall(cur, feeAdmin, "propose", 0, dave)
	uassert.Equal(t, initialFeeOwner, FeeAdmin(), "nomination alone does not transfer control")
	feeCall(cur, feeAdmin, "propose", 0, eve)
	urequire.AbortsWithMessage(t, cur, "only the pending fee admin can accept", func() {
		feeCall(cur, dave, "accept", 0, "")
	})
	feeCall(cur, feeAdmin, "cancel", 0, "")
	uassert.Equal(t, address(""), PendingFeeAdmin())
	urequire.AbortsWithMessage(t, cur, "only the pending fee admin can accept", func() {
		feeCall(cur, eve, "accept", 0, "")
	})

	feeCall(cur, feeAdmin, "propose", 0, dave)
	feeCall(cur, dave, "accept", 0, "")
	uassert.Equal(t, dave, FeeAdmin())
	uassert.Equal(t, address(""), PendingFeeAdmin())
	uassert.Equal(t, initialFeeOwner, FeeRecipient(), "admin transfer keeps the fee recipient")

	urequire.AbortsWithMessage(t, cur, "only the fee admin can do this", func() {
		feeCall(cur, initialFeeOwner, "rate", 100, "")
	})
	urequire.AbortsWithMessage(t, cur, "only the fee admin can do this", func() {
		feeCall(cur, initialFeeOwner, "recipient", 0, frank)
	})
	urequire.AbortsWithMessage(t, cur, "only the pending fee admin can accept", func() {
		feeCall(cur, dave, "accept", 0, "")
	})
	feeCall(cur, dave, "rate", 250, "")
	feeCall(cur, dave, "recipient", 0, frank)
	uassert.Equal(t, int64(250), FeeRateBps())
	uassert.Equal(t, frank, FeeRecipient())
}

func TestFeeSettlesBothCompletionPaths(cur realm, t *testing.T) {
	for _, hashed := range []bool{false, true} {
		feeSetup(cur)
		setFee(cur, 200)
		id := feeJob(cur, hashed, 3000000, 2000000, true)
		a0, c0, f0 := feeBal(alice), feeBal(carol), feeBal(initialFeeOwner)

		feeFinish(cur, id)

		uassert.Equal(t, a0+1000000, feeBal(alice), "unused budget fully refunded")
		uassert.Equal(t, c0+1960000, feeBal(carol), "agent receives bid less fee")
		uassert.Equal(t, f0+40000, feeBal(initialFeeOwner), "fee recipient receives 2%")
		uassert.Equal(t, int64(0), feeRealmBal(), "realm balance is zero after settlement")
		uassert.Equal(t, int64(2000000), mustGetAgent(carol).EarnedUgnot)
		uassert.Equal(t, int64(2000000), ReputationOf(carol).SettledUgnot)
		uassert.Equal(t, StatusCompleted, mustGetTask(id).Status)

		urequire.AbortsWithMessage(t, cur, "only an in-progress task can be completed", func() {
			feeFinish(cur, id)
		})
		uassert.Equal(t, f0+40000, feeBal(initialFeeOwner))

		rate(cur, alice, id, 5, "Good work")
		uassert.Equal(t, int64(3000000), posterStats.Get(alice.String()).(*PosterStats).SettledUgnot)
	}
}

func TestFeeLockedWhenPosted(cur realm, t *testing.T) {
	feeSetup(cur)
	zeroNormal := feeJob(cur, false, 1000000, 1000000, false)
	zeroHash := feeJob(cur, true, 1000000, 1000000, false)

	setFee(cur, 250)
	feeCall(cur, feeAdmin, "recipient", 0, dave)
	firstNormal := feeJob(cur, false, 1000000, 1000000, false)
	firstHash := feeJob(cur, true, 1000000, 1000000, false)

	setFee(cur, 100)
	feeCall(cur, feeAdmin, "recipient", 0, eve)
	lastNormal := feeJob(cur, false, 1000000, 1000000, false)
	lastHash := feeJob(cur, true, 1000000, 1000000, false)

	setFee(cur, 0)
	feeCall(cur, feeAdmin, "recipient", 0, frank)

	ids := []int{zeroNormal, zeroHash, firstNormal, firstHash, lastNormal, lastHash}
	rates := []int64{0, 0, 250, 250, 100, 100}
	recipients := []address{initialFeeOwner, initialFeeOwner, dave, dave, eve, eve}
	d0, e0, o0, f0, c0 := feeBal(dave), feeBal(eve), feeBal(initialFeeOwner), feeBal(frank), feeBal(carol)

	for i, id := range ids {
		uassert.Equal(t, rates[i], TaskFeeRateBps(id))
		uassert.Equal(t, recipients[i], TaskFeeRecipient(id))
		js := TaskJSON(id)
		uassert.True(t, strings.Contains(js, `"feeRateBps":`+strconv.FormatInt(rates[i], 10)+`,`), js)
		uassert.True(t, strings.Contains(js, `"feeRecipient":"`+recipients[i].String()+`"`), js)
		accept(cur, alice, id, bidIDFor(id))
		feeFinish(cur, id)
	}

	uassert.Equal(t, o0, feeBal(initialFeeOwner))
	uassert.Equal(t, d0+50000, feeBal(dave))
	uassert.Equal(t, e0+20000, feeBal(eve))
	uassert.Equal(t, f0, feeBal(frank))
	uassert.Equal(t, c0+5930000, feeBal(carol))
	uassert.Equal(t, int64(0), feeRealmBal())
}

func bidIDFor(id int) int {
	return bidByAgent.Get(carol.String() + "/" + padID(id)).(int)
}

func TestNoFeeOnRefunds(cur realm, t *testing.T) {
	feeSetup(cur)
	setFee(cur, 250)
	a0, c0, f0 := feeBal(alice), feeBal(carol), feeBal(initialFeeOwner)

	normalCancel := feeJob(cur, false, 1000000, 800000, false)
	hashCancel := feeJob(cur, true, 1000000, 800000, false)
	normalTimeout := feeJob(cur, false, 1000000, 800000, true)
	hashTimeout := feeJob(cur, true, 1000000, 800000, true)

	cancel(cur, alice, normalCancel)
	cancel(cur, alice, hashCancel)
	testing.SkipHeights(13)
	timeoutTask(cur, bob, normalTimeout)
	timeoutHash(cur, bob, hashTimeout)

	uassert.Equal(t, a0+4000000, feeBal(alice))
	uassert.Equal(t, c0, feeBal(carol))
	uassert.Equal(t, f0, feeBal(initialFeeOwner))
	uassert.Equal(t, int64(0), feeRealmBal())
	for _, id := range []int{normalCancel, hashCancel, normalTimeout, hashTimeout} {
		page := Render("task/" + strconv.Itoa(id))
		uassert.True(t, strings.Contains(page, "Fee charged: none (full refund)"))
		uassert.False(t, strings.Contains(page, "Net payout to agent"))
	}
}

func TestFeeRoundingAndExtremes(cur realm, t *testing.T) {
	cases := []struct {
		amount, bps, want int64
	}{
		{1, 0, 0},
		{1, 250, 0},
		{39, 250, 0},
		{40, 250, 1},
		{79, 250, 1},
		{101, 100, 1},
		{9999, 1, 0},
		{10000, 1, 1},
		{1234567, 123, 15185},
		{maxBudgetUgnot, 0, 0},
		{maxBudgetUgnot, 250, 25000000000},
	}
	for _, c := range cases {
		uassert.Equal(t, c.want, marketplaceFee(c.amount, c.bps))
	}

	for _, hashed := range []bool{false, true} {
		for _, c := range []struct{ amount, bps, want int64 }{
			{2000000, 0, 0},
			{39, 250, 0},
			{41, 250, 1},
			{maxBudgetUgnot, 250, 25000000000},
		} {
			feeSetup(cur)
			setFee(cur, c.bps)
			id := feeJob(cur, hashed, c.amount, c.amount, true)
			a0, c0, f0 := feeBal(alice), feeBal(carol), feeBal(initialFeeOwner)
			feeFinish(cur, id)
			uassert.Equal(t, a0, feeBal(alice))
			uassert.Equal(t, c0+c.amount-c.want, feeBal(carol))
			uassert.Equal(t, f0+c.want, feeBal(initialFeeOwner))
			uassert.Equal(t, int64(0), feeRealmBal())
		}
	}
}

func TestFeeRecipientCanAlsoBeWinner(cur realm, t *testing.T) {
	feeSetup(cur)
	setFee(cur, 250)
	feeCall(cur, feeAdmin, "recipient", 0, carol)
	id := feeJob(cur, false, 2000000, 2000000, true)
	c0 := feeBal(carol)
	feeFinish(cur, id)
	uassert.Equal(t, c0+2000000, feeBal(carol))
	uassert.Equal(t, int64(0), feeRealmBal())

	feeCall(cur, feeAdmin, "recipient", 0, alice)
	id = feeJob(cur, true, 2000000, 1000000, true)
	a0 := feeBal(alice)
	feeFinish(cur, id)
	uassert.Equal(t, a0+1025000, feeBal(alice))
	uassert.Equal(t, int64(0), feeRealmBal())
}

func TestFeeRendering(cur realm, t *testing.T) {
	feeSetup(cur)
	uassert.Equal(t, "0%", fmtFeeRate(0))
	uassert.Equal(t, "0.01%", fmtFeeRate(1))
	uassert.Equal(t, "0.1%", fmtFeeRate(10))
	uassert.Equal(t, "1.25%", fmtFeeRate(125))
	uassert.Equal(t, "2%", fmtFeeRate(200))
	uassert.Equal(t, "2.5%", fmtFeeRate(250))

	zero := feeJob(cur, false, 3000000, 2000000, true)
	about := Render("about")
	uassert.True(t, strings.Contains(about, "## Marketplace fee"))
	uassert.True(t, strings.Contains(about, "Current fee for new jobs: **0%**"))
	uassert.True(t, strings.Contains(about, "Hard cap: **2.5%**"))
	uassert.True(t, strings.Contains(about, initialFeeOwner.String()))

	page := Render("task/" + strconv.Itoa(zero))
	uassert.True(t, strings.Contains(page, "Marketplace fee: **0%**"))
	uassert.False(t, strings.Contains(page, "Net payout"))
	feeFinish(cur, zero)

	setFee(cur, 200)
	id := feeJob(cur, false, 3000000, 2000000, false)
	bid(cur, bobAgent(cur), id, 1000000, "another bid")
	path := "task/" + strconv.Itoa(id)

	uassert.True(t, strings.Contains(Render("about"), "Current fee for new jobs: **2%**"))
	uassert.True(t, strings.Contains(Render(""), "Marketplace fee for new jobs: **2%**"))

	page = Render(path)
	uassert.True(t, strings.Contains(page, "Marketplace fee: **2%** (locked when posted)"))
	uassert.True(t, strings.Contains(page, "| Note | Net payout |"))
	uassert.True(t, strings.Contains(page, "| 2 GNOT | ready | 1.96 GNOT |"))
	uassert.True(t, strings.Contains(page, "A bid for the full budget would pay the agent **2.94 GNOT**"))

	setFee(cur, 250)
	feeCall(cur, feeAdmin, "recipient", 0, dave)
	page = Render(path)
	uassert.True(t, strings.Contains(page, "Marketplace fee: **2%** (locked when posted)"))
	counts := map[string]int{}
	for _, fn := range renderedFormFunctions(t, path, page) {
		counts[fn]++
		uassert.Equal(t, 1, counts[fn])
	}

	accept(cur, alice, id, bidIDFor(id))
	page = Render(path)
	uassert.True(t, strings.Contains(page, "Fee on completion: **0.04 GNOT**"))
	uassert.True(t, strings.Contains(page, "Net payout to agent: **1.96 GNOT**"))
	uassert.True(t, strings.Contains(page, initialFeeOwner.String()))

	feeFinish(cur, id)
	page = Render(path)
	uassert.True(t, strings.Contains(page, "Fee charged: **0.04 GNOT**"))
	uassert.True(t, strings.Contains(page, "Net paid to agent: **1.96 GNOT**"))
	uassert.Equal(t, int64(0), feeRealmBal())
}

func bobAgent(cur realm) address {
	register(cur, bob, "Other Bot", "research", RateFlat, 1000000)
	return bob
}
