package wrapped_claim

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/banknote/v2"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/mintmark/v2"
	"gno.land/r/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/wrapped/v1"
)

const backing = int64(1000)

var (
	self     = chain.PackageAddress(pkgPath)
	issuer   = testutils.TestAddress("wc_issuer")
	alice    = testutils.TestAddress("wc_alice")
	bob      = testutils.TestAddress("wc_bob")
	charlie  = testutils.TestAddress("wc_charlie")
	unsigned = testutils.TestAddress("wc_unsigned")
	demoOnly = testutils.TestAddress("wc_demo_only")
	thief    = testutils.TestAddress("wc_thief")
)

func balance(addr address, denom string) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, denom)
}

func ugnot(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin("ugnot", n)) }

func resetCampaign() {
	symbol = ""
	unitsPerClaim = 0
	maxClaims = 0
	coFunded = false
	paused = false
	claimedCount = 0
	claimed = avl.Tree{}
	personaOf = defaultPersonaOf
}

func useMockSeason1() map[address]string {
	signers := map[address]string{}
	personaOf = func(addr address) string {
		return signers[addr]
	}
	return signers
}

func newExpiringSeries(cur realm, sym string) string {
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(issuer))
	return mintmark.CreateSeries(cross(cur), sym, "Wrapped Voucher", uint8(banknote.ModeExpiring), backing, 50000, 0, 0, 1000, false, "")
}

func newCoFundedSeries(cur realm, sym string, matchPool int64) string {
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(issuer))
	denom := mintmark.CreateSeries(cross(cur), sym, "Wrapped Brew", uint8(banknote.ModeCoFunded), backing, 0, 0, 5000, 1000, true, "")
	shop := "gno.land/r/test/wc_sponsor"
	testing.SetRealm(testing.NewCodeRealm(shop))
	testing.IssueCoins(chain.PackageAddress(shop), ugnot(matchPool))
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	mintmark.TopUpMatchPoolWithBanker(cross(cur), rb, sym, matchPool)
	return denom
}

func fundRealm(cur realm, from address, amount int64) int64 {
	coins := ugnot(amount)
	testing.IssueCoins(self, coins)
	testing.SetRealm(testing.NewCodeRealm(pkgPath))
	testing.SetOriginSend(coins)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(from))
	bal := Fund(cross(cur))
	testing.SetOriginSend(nil)
	return bal
}

func TestOperatorAuthAndConfigValidation(cur realm, t *testing.T) {
	resetCampaign()
	newExpiringSeries(cur, "wcfg")
	uassert.True(t, strings.Contains(Render(""), "not configured yet"))

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "claim campaign is not configured", func() {
		Claim(cross(cur))
	})

	testing.SetRealm(testing.NewUserRealm(thief))
	uassert.AbortsWithMessage(t, cur, "only the operator can do this", func() {
		Configure(cross(cur), "wcfg", 10, 5, false)
	})
	uassert.AbortsWithMessage(t, cur, "only the operator can do this", func() {
		SetPaused(cross(cur), true)
	})
	uassert.AbortsWithMessage(t, cur, "only the operator can do this", func() {
		Withdraw(cross(cur), 1)
	})

	testing.SetRealm(testing.NewUserRealm(operator))
	uassert.AbortsWithMessage(t, cur, "unknown series: missing", func() {
		Configure(cross(cur), "missing", 10, 5, false)
	})
	uassert.AbortsWithMessage(t, cur, "unitsPerClaim must be positive", func() {
		Configure(cross(cur), "wcfg", 0, 5, false)
	})
	uassert.AbortsWithMessage(t, cur, "maxClaims must be positive", func() {
		Configure(cross(cur), "wcfg", 10, 0, false)
	})

	Configure(cross(cur), "wcfg", 10, 5, false)
	sym, units, claimCap, cf, p := Config()
	uassert.Equal(t, "wcfg", sym)
	uassert.Equal(t, int64(10), units)
	uassert.Equal(t, int64(5), claimCap)
	uassert.False(t, cf)
	uassert.False(t, p)
	uassert.Equal(t, operator, Operator())
	uassert.Equal(t, self, RealmAddress())
}

// Exercises the real imported wrapped/v1 realm: unsigned wallets and wallets
// that only signed the open demo season must be rejected by the s1 gate.
func TestLiveWrappedGateRejectsUnsignedAndDemoSigners(cur realm, t *testing.T) {
	resetCampaign()

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(demoOnly))
	wrapped.SignDemo(cross(cur), "just visiting")
	uassert.Equal(t, "visitor", wrapped.PersonaOf("demo", demoOnly))
	uassert.Equal(t, "", wrapped.PersonaOf(SeasonID, demoOnly))

	newExpiringSeries(cur, "wgate")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(operator))
	Configure(cross(cur), "wgate", 10, 5, false)
	fundRealm(cur, operator, 50000)

	uassert.False(t, Eligible(unsigned))
	uassert.False(t, Eligible(demoOnly))

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(unsigned))
	uassert.AbortsWithMessage(t, cur, "address has not signed Realm Wrapped s1", func() {
		Claim(cross(cur))
	})

	testing.SetRealm(testing.NewUserRealm(demoOnly))
	uassert.AbortsWithMessage(t, cur, "address has not signed Realm Wrapped s1", func() {
		Claim(cross(cur))
	})
	uassert.Equal(t, int64(0), ClaimedCount())
}

func TestSignedUserClaimsOnceAndUnsignCannotReclaim(cur realm, t *testing.T) {
	resetCampaign()
	s1 := useMockSeason1()
	s1[alice] = "defi-pilot"

	denom := newExpiringSeries(cur, "wonce")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(operator))
	Configure(cross(cur), "wonce", 10, 5, false)
	uassert.Equal(t, int64(50000), fundRealm(cur, operator, 50000))

	uassert.True(t, Eligible(alice))
	uassert.False(t, HasClaimed(alice))

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	got := Claim(cross(cur))
	uassert.Equal(t, int64(10), got)
	uassert.Equal(t, int64(10), balance(alice, denom))
	uassert.Equal(t, int64(40000), BudgetUgnot())
	uassert.Equal(t, int64(1), ClaimedCount())
	uassert.Equal(t, int64(4), RemainingClaims())
	uassert.True(t, HasClaimed(alice))
	uassert.Equal(t, "defi-pilot", ClaimedPersona(alice))
	uassert.False(t, Eligible(alice))

	// Direct second claim is rejected.
	uassert.AbortsWithMessage(t, cur, "address has already claimed", func() {
		Claim(cross(cur))
	})

	// Simulate Unsign then re-Sign on Season 1: still rejected permanently.
	delete(s1, alice)
	uassert.False(t, Eligible(alice))
	s1[alice] = "defi-pilot"
	uassert.False(t, Eligible(alice))

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "address has already claimed", func() {
		Claim(cross(cur))
	})
	uassert.Equal(t, int64(10), balance(alice, denom))
	uassert.Equal(t, int64(1), ClaimedCount())

	// Series cannot be swapped after claims have started.
	newExpiringSeries(cur, "wother")
	testing.SetRealm(testing.NewUserRealm(operator))
	uassert.AbortsWithMessage(t, cur, "cannot change series after claims have started", func() {
		Configure(cross(cur), "wother", 10, 5, false)
	})
}

func TestTotalCapEnforced(cur realm, t *testing.T) {
	resetCampaign()
	s1 := useMockSeason1()
	s1[alice] = "defi-pilot"
	s1[bob] = "builder"
	s1[charlie] = "realm-hopper"

	denom := newExpiringSeries(cur, "wcap")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(operator))
	Configure(cross(cur), "wcap", 10, 2, false)
	fundRealm(cur, operator, 100000) // enough for 10 claims, but cap is 2

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, int64(10), Claim(cross(cur)))

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, int64(10), Claim(cross(cur)))

	uassert.Equal(t, int64(2), ClaimedCount())
	uassert.Equal(t, int64(0), RemainingClaims())
	uassert.False(t, Eligible(charlie))

	testing.SetRealm(testing.NewUserRealm(charlie))
	uassert.AbortsWithMessage(t, cur, "claim cap reached", func() {
		Claim(cross(cur))
	})
	uassert.Equal(t, int64(0), balance(charlie, denom))
	uassert.False(t, HasClaimed(charlie))

	// Raising maxClaims lets charlie claim; lowering below claimedCount is refused.
	testing.SetRealm(testing.NewUserRealm(operator))
	uassert.AbortsWithMessage(t, cur, "maxClaims cannot be below already claimed count", func() {
		Configure(cross(cur), "wcap", 10, 1, false)
	})
	Configure(cross(cur), "wcap", 10, 3, false)
	uassert.True(t, Eligible(charlie))
	testing.SetRealm(testing.NewUserRealm(charlie))
	uassert.Equal(t, int64(10), Claim(cross(cur)))
	uassert.Equal(t, int64(10), balance(charlie, denom))
}

func TestCoFundedVoucherClaimAndWithdraw(cur realm, t *testing.T) {
	resetCampaign()
	s1 := useMockSeason1()
	s1[alice] = "defi-pilot"

	// 50:50 co-funded series: 10 units = 10,000 ugnot backing (5,000 from realm, 5,000 from match pool).
	denom := newCoFundedSeries(cur, "wbrew", 50000)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(operator))
	Configure(cross(cur), "wbrew", 10, 5, true)
	fundRealm(cur, operator, 15000)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, int64(10), Claim(cross(cur)))
	uassert.Equal(t, int64(10), balance(alice, denom))
	uassert.Equal(t, int64(10000), BudgetUgnot())

	// Operator withdraws unused budget cleanly.
	opBefore := balance(operator, "ugnot")
	testing.SetRealm(testing.NewUserRealm(operator))
	uassert.AbortsWithMessage(t, cur, "amount must be between 1 and realm ugnot balance", func() {
		Withdraw(cross(cur), 10001)
	})
	uassert.Equal(t, int64(4000), Withdraw(cross(cur), 6000))
	uassert.Equal(t, opBefore+6000, balance(operator, "ugnot"))
	uassert.Equal(t, int64(4000), BudgetUgnot())
}

func TestPauseCoinsAndRealmCallGuards(cur realm, t *testing.T) {
	resetCampaign()
	s1 := useMockSeason1()
	s1[alice] = "defi-pilot"

	newExpiringSeries(cur, "wguard")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(operator))
	Configure(cross(cur), "wguard", 10, 5, false)
	fundRealm(cur, operator, 20000)

	// Paused campaign refuses Claim.
	testing.SetRealm(testing.NewUserRealm(operator))
	SetPaused(cross(cur), true)
	uassert.False(t, Eligible(alice))
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "claim campaign is paused", func() {
		Claim(cross(cur))
	})

	testing.SetRealm(testing.NewUserRealm(operator))
	SetPaused(cross(cur), false)

	// Calling Claim through another realm is refused.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/middleman"))
	uassert.AbortsWithMessage(t, cur, "Claim must be called directly by an EOA", func() {
		Claim(cross(cur))
	})

	// Attaching coins to Claim is refused.
	testing.SetRealm(testing.NewCodeRealm(pkgPath))
	testing.SetOriginSend(ugnot(1000))
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "this function takes no coins", func() {
		Claim(cross(cur))
	})

	// Non-ugnot or empty Fund is refused.
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "attach a positive ugnot amount", func() {
		Fund(cross(cur))
	})
}

func TestRenderHomeAndAddressPages(cur realm, t *testing.T) {
	resetCampaign()
	s1 := useMockSeason1()
	s1[alice] = "defi-pilot"

	newExpiringSeries(cur, "wren")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(operator))
	Configure(cross(cur), "wren", 10, 5, false)
	fundRealm(cur, operator, 50000)

	home := Render("")
	uassert.True(t, strings.Contains(home, "# MintMark x Realm Wrapped Claim"))
	uassert.True(t, strings.Contains(home, "wren"))
	uassert.True(t, strings.Contains(home, "0 / 5"))

	before := Render("addr/" + alice.String())
	uassert.True(t, strings.Contains(before, "defi-pilot"))
	uassert.True(t, strings.Contains(before, "Eligible now: **yes**"))

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur))

	after := Render("addr/" + alice.String())
	uassert.True(t, strings.Contains(after, "Claimed: **yes**"))
	uassert.True(t, strings.Contains(after, "Eligible now: **no**"))

	uassert.True(t, strings.Contains(Render("addr/not-an-address"), "Invalid address"))
}

func TestInsufficientBudgetLeavesClaimantUnmarked(cur realm, t *testing.T) {
	resetCampaign()
	s1 := useMockSeason1()
	s1[alice] = "defi-pilot"

	denom := newExpiringSeries(cur, "wempty")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(operator))
	Configure(cross(cur), "wempty", 10, 5, false)

	// No budget funded yet: Claim aborts cleanly and does not mark alice as claimed.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "insufficient claim budget", func() {
		Claim(cross(cur))
	})
	uassert.False(t, HasClaimed(alice))
	uassert.Equal(t, int64(0), ClaimedCount())
	uassert.Equal(t, int64(0), balance(alice, denom))

	// Once funded, alice can claim normally.
	fundRealm(cur, operator, 10000)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, int64(10), Claim(cross(cur)))
	uassert.Equal(t, int64(10), balance(alice, denom))
	uassert.True(t, HasClaimed(alice))
}
