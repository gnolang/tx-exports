package launcher

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/gnoland/wugnot"
)

// What these tests cover, and what they do not.
//
// Covered here: the curve math, create plus duplicate symbol, the buy
// and sell settlement (mint, burn, price movement, fee accounting),
// graduation to escrow, and the fixed supply cap.
//
// The live WUGNOT flow is NOT covered here on purpose. Funding a buyer
// means calling wugnot.Deposit, and Deposit refuses anything but a
// direct origin call, which a unit test can never be. That flow is
// covered instead by filetests/z0_moonshine_filetest.gno, where main
// runs as the message origin, exactly like a real transaction.
//
// Not covered anywhere yet: the live GnoSwap pool creation step, which
// does not exist in this version. Graduate stops at escrow on purpose.

func launch(cur realm, creator address, name, symbol string) string {
	testing.SetOriginCaller(creator)
	return Create(cross(cur), name, symbol, "", "")
}

var factoryAddr = chain.PackageAddress("gno.land/r/moonshine/launcher")

func TestCreate(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	id := launch(cur, creator, "Alpha", "ALPHA")

	info := GetToken(id)
	uassert.Equal(t, "Alpha", info.Name, "name")
	uassert.Equal(t, "ALPHA", info.Symbol, "symbol")
	uassert.Equal(t, creator, info.Creator, "creator")
	uassert.Equal(t, int64(0), info.Sold, "sold starts at zero")
	uassert.Equal(t, int64(0), info.Reserve, "reserve starts at zero")
	uassert.Equal(t, int64(0), info.TotalSupply, "nothing minted at create")
	uassert.Equal(t, false, info.Graduated, "not graduated")

	ids := ListTokens()
	uassert.Equal(t, 1, len(ids), "one token listed")
	uassert.Equal(t, id, ids[0], "listed id matches")

	uassert.Equal(t, int64(37500000), Price(id), "opening price")
	uassert.True(t, strings.Contains(Render(""), "ALPHA"), "render lists the token")
}

func TestCreateDuplicateSymbol(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	launch(cur, creator, "Beta", "BETA")

	testing.SetOriginCaller(creator)
	uassert.AbortsWithMessage(t, cur, "token already exists", func() {
		Create(cross(cur), "Beta Copy", "BETA", "", "")
	})
}

func TestUnknownToken(cur realm, t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "unknown token", func() {
		GetToken("gno.land/r/moonshine/launcher.NOPE.0000001")
	})
}

func TestCurveMath(cur realm, t *testing.T) {
	uassert.Equal(t, int64(37500000), curvePrice(0, 0), "opening price")
	uassert.Equal(t, int64(261247), buyOut(0, 0, 9800), "buy out for 9800 net")
	uassert.Equal(t, int64(26), buyOut(0, 0, 1), "tiny buy still buys some")
	uassert.Equal(t, int64(0), buyOut(0, 0, 0), "zero pay buys nothing")
	uassert.Equal(t, int64(0), buyOut(0, 0, -5), "negative pay buys nothing")
	uassert.Equal(t, int64(0), buyOut(0, 800_000_000, 1000), "empty curve sells nothing")
	uassert.Equal(t, int64(0), buyOut(0, 799_999_999, 1_000_000_000), "last token cannot be priced out of nothing")
	uassert.Equal(t, int64(615384615), buyOut(0, 0, 100_000_000), "giant buy stays under the curve supply")
	uassert.Equal(t, int64(3), sellOut(0, 0, 100), "small sell pays a few wugnot")
	uassert.Equal(t, int64(9799), sellOut(9800, 261247, 261247), "selling everything returns the reserve, minus a rounding unit")
	uassert.True(t, curvePrice(9800, 261247) > curvePrice(0, 0), "price rises after a buy")
	uassert.True(t, buyOut(0, 0, 100_000_000) < 800_000_000, "no buy can pass the curve supply")
}

func TestBuyAndSellSettle(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	buyer := testutils.TestAddress("buyer")
	id := launch(cur, creator, "Gamma", "GAMMA")
	st := mustGet(id)

	out := applyBuy(st, buyer, 10_000)
	uassert.Equal(t, int64(261247), out, "tokens bought")
	uassert.Equal(t, int64(261247), st.token.BalanceOf(buyer), "buyer token balance")
	uassert.Equal(t, int64(261247), st.sold, "sold after buy")
	uassert.Equal(t, int64(9800), st.reserve, "reserve is the net payment")
	uassert.Equal(t, int64(100), st.protocolFees, "protocol fee is 1 percent")
	uassert.Equal(t, int64(261247), st.token.TotalSupply(), "supply is what sold")
	uassert.Equal(t, int64(0), wugnot.BalanceOf(creator), "settling moves no wugnot")
	uassert.True(t, Price(id) > 37500000, "price moved up")

	priceAfterBuy := Price(id)
	half := out / 2
	payout := applySell(st, buyer, half)
	uassert.Equal(t, sellOut(9800, 261247, half), payout, "payout matches the curve")
	uassert.True(t, payout > 0, "sell pays something")
	uassert.Equal(t, int64(261247)-half, st.sold, "sold falls after a sell")
	uassert.Equal(t, int64(9800)-payout, st.reserve, "reserve falls after a sell")
	uassert.Equal(t, int64(261247)-half, st.token.BalanceOf(buyer), "buyer keeps the rest")
	uassert.Equal(t, int64(261247)-half, st.token.TotalSupply(), "burn shrinks supply")
	uassert.True(t, Price(id) < priceAfterBuy, "price moved down")
}

func TestSellWithoutBalance(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	buyer := testutils.TestAddress("buyer")
	id := launch(cur, creator, "Delta", "DELTA")

	testing.SetOriginCaller(buyer)
	uassert.AbortsWithMessage(t, cur, "insufficient balance", func() {
		Sell(cross(cur), id, 100)
	})
}

func TestFeesOnApply(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	buyer := testutils.TestAddress("buyer")
	id := launch(cur, creator, "Epsil", "EPSIL")
	st := mustGet(id)

	out := applyBuy(st, buyer, 10_000)
	uassert.Equal(t, int64(261247), out, "tokens minted")
	uassert.Equal(t, int64(9800), st.reserve, "reserve is net of fees")
	uassert.Equal(t, int64(100), st.protocolFees, "protocol fee kept")
	uassert.Equal(t, int64(0), wugnot.BalanceOf(creator), "apply moves no wugnot, the wrapper pays the creator")
}

func TestSupplyCap(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	buyer := testutils.TestAddress("buyer")
	id := launch(cur, creator, "Zeta", "ZETA")
	st := mustGet(id)

	applyBuy(st, buyer, 100_000_000)
	applyBuy(st, buyer, 100_000_000)
	applyBuy(st, buyer, 100_000_000)
	uassert.True(t, st.sold < 800_000_000, "three giant buys still leave curve supply")
	uassert.Equal(t, st.sold, st.token.TotalSupply(), "supply is exactly what sold")

	uassert.PanicsWithMessage(t, cur, "buy too small", func() {
		applyBuy(st, buyer, 1)
	})

	testing.SetOriginCaller(creator)
	Graduate(cross(cur), id)
	uassert.Equal(t, st.sold+200_000_000, st.token.TotalSupply(), "graduation mints only the pool reserve")
	uassert.True(t, st.token.TotalSupply() <= 1_000_000_000, "supply never passes the fixed cap")
}

func TestGraduation(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	buyer := testutils.TestAddress("buyer")
	id := launch(cur, creator, "Eta", "ETA")
	st := mustGet(id)

	testing.SetOriginCaller(creator)
	uassert.AbortsWithMessage(t, cur, "curve not full yet", func() {
		Graduate(cross(cur), id)
	})

	applyBuy(st, buyer, 100_000)
	uassert.Equal(t, int64(98000), st.reserve, "reserve clears the threshold")

	testing.SetOriginCaller(creator)
	Graduate(cross(cur), id)

	_, _, graduated := CurveState(id)
	uassert.Equal(t, true, graduated, "graduated")
	escTokens, escWugnot := GraduationEscrow(id)
	uassert.Equal(t, int64(200_000_000), escTokens, "pool reserve in escrow")
	uassert.Equal(t, int64(98000), escWugnot, "collected wugnot in escrow")
	uassert.Equal(t, int64(200_000_000), st.token.BalanceOf(factoryAddr), "factory holds the pool reserve")

	testing.SetOriginCaller(buyer)
	uassert.AbortsWithMessage(t, cur, "token graduated", func() {
		Buy(cross(cur), id, 1000)
	})
	uassert.AbortsWithMessage(t, cur, "token graduated", func() {
		Sell(cross(cur), id, 100)
	})

	testing.SetOriginCaller(creator)
	uassert.AbortsWithMessage(t, cur, "token already graduated", func() {
		Graduate(cross(cur), id)
	})
}
