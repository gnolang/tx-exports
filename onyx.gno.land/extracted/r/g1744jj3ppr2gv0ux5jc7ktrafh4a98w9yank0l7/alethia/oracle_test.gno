package alethia

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strings"
	"testing"

	palethia "gno.land/p/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

func TestAssertAndSettleHappyPath(cur realm, t *testing.T) {
	pkgAddr := chain.PackageAddress("gno.land/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia")
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))

	proposer := testutils.TestAddress("proposer1")
	arb := testutils.TestAddress("arbiter1")
	arbiter = arb
	minBond = palethia.DefaultMinBond

	bond := chain.NewCoins(chain.NewCoin("ugnot", 2_000_000))
	testing.SetRealm(testing.NewUserRealm(proposer))
	testing.SetOriginSend(bond)

	id := AssertTruth(cross(cur), "ETH closed above $4,000", 20)
	urequire.Equal(t, uint64(1), id)

	a, ok := GetAssertion(id)
	urequire.True(t, ok)
	uassert.Equal(t, uint8(palethia.StatusOpen), uint8(a.Status))
	uassert.Equal(t, int64(2_000_000), a.Bond)

	settled, _ := GetTruth(id)
	uassert.False(t, settled)

	// Advance height past liveness window
	testing.SkipHeights(20)

	testing.SetOriginSend(nil)
	res := SettleAssertion(cross(cur), id)
	uassert.True(t, res)

	settled, outcome := GetTruth(id)
	uassert.True(t, settled)
	uassert.True(t, outcome)

	// Proposer got their 2,000,000 ugnot bond back
	ro := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(2_000_000), ro.GetCoin(proposer, "ugnot"))
}

func TestDisputeAndArbiterResolution_DisputerWins(cur realm, t *testing.T) {
	pkgAddr := chain.PackageAddress("gno.land/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia")
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))

	proposer := testutils.TestAddress("proposer2")
	disputer := testutils.TestAddress("disputer2")
	arb := testutils.TestAddress("arbiter2")
	arbiter = arb

	bondAmt := int64(1_500_000)
	bond := chain.NewCoins(chain.NewCoin("ugnot", bondAmt))

	testing.SetRealm(testing.NewUserRealm(proposer))
	testing.SetOriginSend(bond)
	id := AssertTruth(cross(cur), "False claim about block height", 50)

	testing.SkipHeights(5)

	// Disputer matches bond
	testing.SetRealm(testing.NewUserRealm(disputer))
	testing.SetOriginSend(bond)
	DisputeAssertion(cross(cur), id)

	a, ok := GetAssertion(id)
	urequire.True(t, ok)
	uassert.Equal(t, uint8(palethia.StatusDisputed), uint8(a.Status))
	uassert.Equal(t, disputer, a.Disputer)

	// Arbiter resolves as FALSE -> disputer wins both bonds (3,000,000 ugnot)
	testing.SetRealm(testing.NewUserRealm(arb))
	testing.SetOriginSend(nil)
	ResolveDispute(cross(cur), id, false)

	settled, outcome := GetTruth(id)
	uassert.True(t, settled)
	uassert.False(t, outcome)

	ro := banker.NewReadonlyBanker()
	uassert.Equal(t, bondAmt*2, ro.GetCoin(disputer, "ugnot"))
}

func TestDisputeAndArbiterResolution_ProposerWins(cur realm, t *testing.T) {
	pkgAddr := chain.PackageAddress("gno.land/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia")
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))

	proposer := testutils.TestAddress("proposer3")
	disputer := testutils.TestAddress("disputer3")
	arb := testutils.TestAddress("arbiter3")
	arbiter = arb

	bondAmt := int64(1_000_000)
	bond := chain.NewCoins(chain.NewCoin("ugnot", bondAmt))

	testing.SetRealm(testing.NewUserRealm(proposer))
	testing.SetOriginSend(bond)
	id := AssertTruth(cross(cur), "True claim challenged maliciously", 30)

	testing.SetRealm(testing.NewUserRealm(disputer))
	testing.SetOriginSend(bond)
	DisputeAssertion(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(arb))
	testing.SetOriginSend(nil)
	ResolveDispute(cross(cur), id, true)

	settled, outcome := GetTruth(id)
	uassert.True(t, settled)
	uassert.True(t, outcome)

	ro := banker.NewReadonlyBanker()
	uassert.Equal(t, bondAmt*2, ro.GetCoin(proposer, "ugnot"))
}

func TestEarlySettlePanics(cur realm, t *testing.T) {
	proposer := testutils.TestAddress("proposer4")
	testing.SetRealm(testing.NewUserRealm(proposer))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	id := AssertTruth(cross(cur), "Pending claim", 40)

	testing.SkipHeights(10) // still 30 blocks left
	testing.SetOriginSend(nil)

	uassert.AbortsWithMessage(t, cur, palethia.ErrLivenessActive.Error(), func() {
		SettleAssertion(cross(cur), id)
	})

	_ = runtime.ChainHeight()
}

func TestRenderDashboardAndDetail(cur realm, t *testing.T) {
	out := Render("")
	uassert.True(t, strings.Contains(out, "Alethia"))
	uassert.True(t, strings.Contains(out, "Protocol Metrics"))

	detail := Render("assertion/1")
	uassert.True(t, strings.Contains(detail, "Assertion #1"))
}
