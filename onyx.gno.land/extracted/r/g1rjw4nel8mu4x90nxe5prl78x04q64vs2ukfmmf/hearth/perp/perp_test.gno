package perp

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	"gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/husd"
	"gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/oracle"
)

const admin = address("g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf")

var (
	lp     = testutils.TestAddress("lp")
	alice = testutils.TestAddress("alice")
	shorty = testutils.TestAddress("shorty")
	keeper = testutils.TestAddress("keeper")
)

func TestMarkets(cur realm, t *testing.T) {
	uassert.Equal(t, 5, len(markets))
	uassert.True(t, strings.Contains(MarketsJSON(), `"symbol":"BTC"`))
}

func TestPerpLifecycle(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin))
	oracle.SetPrices(cross(cur), "BTC=10000000000000,ETH=400000000000")
	me := PerpAddress()

	// LP seeds the vault with 1,000 HUSD.
	testing.SetRealm(testing.NewUserRealm(lp))
	husd.Faucet(cross(cur))
	husd.Approve(cross(cur), me, 1_000_000_000)
	DepositLiquidity(cross(cur), 1_000_000_000)
	uassert.Equal(t, int64(1_000_000_000), NAV())

	// Trader: 10x long BTC, 50 HUSD margin, 500 HUSD size.
	testing.SetRealm(testing.NewUserRealm(alice))
	husd.Faucet(cross(cur))
	husd.Approve(cross(cur), me, 1_000_000_000)
	uassert.AbortsContains(t, cur, "leverage above", func() {
		OpenPosition(cross(cur), "BTC", true, 10_000_000, 500_000_000, 0, 0)
	})
	id := OpenPosition(cross(cur), "BTC", true, 50_000_000, 500_000_000, 0, 0)
	p := mustPosition(id)
	uassert.Equal(t, int64(49_700_000), p.Margin) // 6 bps fee = 0.30
	uassert.True(t, p.EntryPrice > 10000000000000, "spread paid on entry")
	balBefore := husd.BalanceOf(alice)

	// BTC +5%: PnL ~ +25 HUSD.
	testing.SetRealm(testing.NewUserRealm(admin))
	oracle.SetPrices(cross(cur), "BTC=10500000000000")
	testing.SetRealm(testing.NewUserRealm(alice))
	ClosePosition(cross(cur), id, 0)
	got := husd.BalanceOf(alice) - balBefore
	uassert.True(t, got > 74_000_000 && got < 75_000_000, "payout ~ margin + 25 profit - fees")
	uassert.True(t, NAV() < 1_000_000_000, "vault paid the profit")

	// Short ETH 20x near max; ETH pumps 5% -> liquidatable.
	testing.SetRealm(testing.NewUserRealm(shorty))
	husd.Faucet(cross(cur))
	husd.Approve(cross(cur), me, 1_000_000_000)
	sid := OpenPosition(cross(cur), "ETH", false, 20_000_000, 390_000_000, 0, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "not your position", func() {
		ClosePosition(cross(cur), sid, 0)
	})
	testing.SetRealm(testing.NewUserRealm(keeper))
	uassert.AbortsContains(t, cur, "position is healthy", func() {
		Liquidate(cross(cur), sid)
	})
	lpx := mustPosition(sid).liqPrice(markets[1], markets[1].FundingIndex)
	uassert.True(t, lpx > 400000000000 && lpx < 420000000000, "liq price a few % above entry")
	testing.SetRealm(testing.NewUserRealm(admin))
	oracle.SetPrices(cross(cur), "ETH=420000000000")
	navBefore := NAV()
	testing.SetRealm(testing.NewUserRealm(keeper))
	Liquidate(cross(cur), sid)
	uassert.True(t, husd.BalanceOf(keeper) > 0, "keeper earns the liquidation fee")
	uassert.Equal(t, 0, len(mustPositionsOf(shorty)))
	uassert.True(t, vault.Cash > 0 && NAV() >= navBefore, "vault keeps the margin")

	// Long with take-profit: anyone can execute once hit.
	testing.SetRealm(testing.NewUserRealm(alice))
	tid := OpenPosition(cross(cur), "BTC", true, 40_000_000, 200_000_000, 11000000000000, 9000000000000)
	testing.SetRealm(testing.NewUserRealm(keeper))
	uassert.AbortsContains(t, cur, "no trigger hit", func() {
		ExecuteTrigger(cross(cur), tid)
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	oracle.SetPrices(cross(cur), "BTC=11100000000000")
	testing.SetRealm(testing.NewUserRealm(keeper))
	kb := husd.BalanceOf(keeper)
	ExecuteTrigger(cross(cur), tid)
	uassert.Equal(t, KeeperFee, husd.BalanceOf(keeper)-kb)
	uassert.Equal(t, int64(0), int64(positions.Size()))
	uassert.True(t, strings.Contains(TradesJSON(5), `"kind":"tp"`))

	// Funding: lone long pays over time.
	testing.SetRealm(testing.NewUserRealm(alice))
	fid := OpenPosition(cross(cur), "BTC", true, 50_000_000, 200_000_000, 0, 0)
	testing.SkipHeights(17280) // ~1 day at 5s
	testing.SetRealm(testing.NewUserRealm(admin))
	oracle.SetPrices(cross(cur), "BTC=11100000000000")
	m := markets[0]
	owed := mustPosition(fid).fundingOwed(m.fundingIndexAt(m.LastFunding + 86400))
	uassert.True(t, owed >= 1_150_000 && owed <= 1_250_000, "~0.6%/day at full skew")

	// LP withdraws everything not reserved.
	testing.SetRealm(testing.NewUserRealm(alice))
	ClosePosition(cross(cur), fid, 0)
	testing.SetRealm(testing.NewUserRealm(lp))
	cash := vault.Cash
	WithdrawLiquidity(cross(cur), 0)
	uassert.Equal(t, cash, husd.BalanceOf(lp))
	uassert.Equal(t, int64(0), vault.TotalShares)
	uassert.True(t, strings.Contains(Render(""), "BTC-PERP"))
}

func TestAdmin(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "", func() {
		SetPaused(cross(cur), "BTC", true)
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.AbortsContains(t, cur, "maintenance margin", func() {
		SetMarketParams(cross(cur), "BTC", 50, 200, 6, 2, 1, 1)
	})
}

func mustPositionsOf(a address) []string {
	var ids []string
	ownerIndex(a).Iterate("", "", func(k string, _ any) bool {
		ids = append(ids, k)
		return false
	})
	return ids
}
