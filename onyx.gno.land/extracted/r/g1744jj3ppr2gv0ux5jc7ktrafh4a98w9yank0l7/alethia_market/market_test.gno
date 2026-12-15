package alethia_market

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
	"gno.land/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia"
)

func TestEndToEndMarketSettledByAlethia(cur realm, t *testing.T) {
	oracleAddr := chain.PackageAddress("gno.land/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia")
	marketAddr := chain.PackageAddress("gno.land/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia_market")
	testing.IssueCoins(oracleAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))
	testing.IssueCoins(marketAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))

	creator := testutils.TestAddress("creator1")
	alice := testutils.TestAddress("alice1")
	bob := testutils.TestAddress("bob1")
	proposer := testutils.TestAddress("oracle_proposer")

	// 1. Create market
	testing.SetRealm(testing.NewUserRealm(creator))
	claim := "Gno mainnet launched before Dec 2026"
	mID := CreateMarket(cross(cur), "Did Gno mainnet launch before Dec 2026?", claim, 15)
	urequire.Equal(t, uint64(1), mID)

	// 2. Alice bets 2 GNOT on YES, Bob bets 1 GNOT on NO
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 2_000_000)))
	BetYes(cross(cur), mID)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	BetNo(cross(cur), mID)

	// 3. Advance past market close height
	testing.SkipHeights(15)

	// 4. Proposer submits matching claim to Alethia Optimistic Oracle
	testing.SetRealm(testing.NewUserRealm(proposer))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	aID := alethia.AssertTruth(cross(cur), claim, 10)

	// 5. Link Alethia assertion to market
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(nil)
	LinkAssertion(cross(cur), mID, aID)

	// 6. Advance past Alethia liveness window & settle assertion
	testing.SkipHeights(10)
	alethia.SettleAssertion(cross(cur), aID)

	// 7. Finalize market via Alethia GetTruth() and Alice claims total 3 GNOT pool
	outcome := FinalizeMarket(cross(cur), mID)
	uassert.True(t, outcome)

	testing.SetRealm(testing.NewUserRealm(alice))
	payout := ClaimPayout(cross(cur), mID)
	uassert.Equal(t, int64(3_000_000), payout)

	ro := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(3_000_000), ro.GetCoin(alice, "ugnot"))

	// Render check
	uassert.True(t, strings.Contains(Render(""), "RESOLVED: YES"))
	uassert.True(t, strings.Contains(Render("market/1"), "Did Gno mainnet launch"))
}
