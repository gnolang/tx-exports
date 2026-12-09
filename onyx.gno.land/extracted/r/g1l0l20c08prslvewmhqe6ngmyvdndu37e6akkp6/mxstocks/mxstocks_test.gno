package mxstocks

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// Every faucet claim uses a distinct (caller, symbol) pair so tests stay
// independent of each other and of the shared block height.

func TestSymbols(cur realm, t *testing.T) {
	got := Symbols()
	want := []string{"mAAPL", "mMSFT", "mNVDA", "mGOOGL", "mAMZN", "mMETA", "mTSLA"}
	uassert.Equal(t, len(want), len(got))
	for i := range want {
		uassert.Equal(t, want[i], got[i], "symbol "+want[i])
	}
}

func TestInitCreatedAndRegisteredTokens(cur realm, t *testing.T) {
	for _, s := range specs {
		key := TokenKey(s.symbol)
		token := grc20reg.Get(key)
		uassert.True(t, token != nil, "registry should contain "+key)
		uassert.Equal(t, s.name, token.GetName())
		uassert.Equal(t, s.symbol, token.GetSymbol())
		uassert.Equal(t, TokenDecimals, token.GetDecimals())
		uassert.Equal(t, int64(0), TotalSupply(s.symbol))
	}
	uassert.Equal(t, "gno.land/r/g1l0l20c08prslvewmhqe6ngmyvdndu37e6akkp6/mxstocks.mAAPL", TokenKey("mAAPL"))
}

func TestFaucetMintsToCaller(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	testing.SetOriginCaller(alice)

	uassert.Equal(t, int64(0), BalanceOf("mNVDA", alice))
	Faucet(cross(cur), "mNVDA")
	uassert.Equal(t, FaucetAmount, BalanceOf("mNVDA", alice))
	uassert.Equal(t, FaucetAmount, TotalSupply("mNVDA"))
}

func TestFaucetCooldown(cur realm, t *testing.T) {
	bob := testutils.TestAddress("bob")
	testing.SetOriginCaller(bob)

	Faucet(cross(cur), "mMSFT")
	uassert.Equal(t, FaucetAmount, BalanceOf("mMSFT", bob))

	// Same block: rejected.
	uassert.AbortsContains(t, cur, "cooldown", func() { Faucet(cross(cur), "mMSFT") })

	// 499 blocks later: still rejected, and nothing was minted.
	testing.SkipHeights(499)
	uassert.AbortsContains(t, cur, "cooldown", func() { Faucet(cross(cur), "mMSFT") })
	uassert.Equal(t, FaucetAmount, BalanceOf("mMSFT", bob))

	// 500 blocks after the claim: allowed again.
	testing.SkipHeights(1)
	Faucet(cross(cur), "mMSFT")
	uassert.Equal(t, int64(2*FaucetAmount), BalanceOf("mMSFT", bob))
}

func TestFaucetCooldownIsPerCallerAndSymbol(cur realm, t *testing.T) {
	carol := testutils.TestAddress("carol")
	dave := testutils.TestAddress("dave")

	testing.SetOriginCaller(carol)
	Faucet(cross(cur), "mTSLA") // carol's first mTSLA claim

	// A different caller, same symbol and block: allowed.
	testing.SetOriginCaller(dave)
	Faucet(cross(cur), "mTSLA")
	uassert.Equal(t, FaucetAmount, BalanceOf("mTSLA", dave))

	// The same caller, a different symbol: allowed.
	testing.SetOriginCaller(carol)
	Faucet(cross(cur), "mMETA")
	uassert.Equal(t, FaucetAmount, BalanceOf("mMETA", carol))
}

func TestFaucetUnknownSymbol(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	testing.SetOriginCaller(alice)
	uassert.AbortsContains(t, cur, "unknown symbol", func() { Faucet(cross(cur), "mBTC") })
}

func TestTransferMovesBalance(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	testing.SetOriginCaller(alice)

	Faucet(cross(cur), "mAMZN")
	Transfer(cross(cur), "mAMZN", bob, 250_000_000)
	uassert.Equal(t, int64(FaucetAmount-250_000_000), BalanceOf("mAMZN", alice))
	uassert.Equal(t, int64(250_000_000), BalanceOf("mAMZN", bob))
}

func TestTransferInsufficientBalance(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	testing.SetOriginCaller(alice)

	Faucet(cross(cur), "mAAPL")
	uassert.AbortsContains(t, cur, "insufficient balance", func() {
		Transfer(cross(cur), "mAAPL", bob, FaucetAmount+1)
	})
}

func TestTransferUnknownSymbol(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	testing.SetOriginCaller(alice)
	uassert.AbortsContains(t, cur, "unknown symbol", func() {
		Transfer(cross(cur), "mBTC", bob, 1)
	})
}

func TestApproveSetsAllowanceForRealmSpender(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	vault := chain.PackageAddress(BasketsPath)
	testing.SetOriginCaller(alice)

	uassert.Equal(t, int64(0), Allowance("mGOOGL", alice, vault))
	Approve(cross(cur), "mGOOGL", vault, 777_000_000)
	uassert.Equal(t, int64(777_000_000), Allowance("mGOOGL", alice, vault))
}

func TestApproveUnknownSymbol(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	vault := chain.PackageAddress(BasketsPath)
	testing.SetOriginCaller(alice)
	uassert.AbortsContains(t, cur, "unknown symbol", func() {
		Approve(cross(cur), "mBTC", vault, 1)
	})
}

func TestApproveThenPullThroughRegistry(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	vault := chain.PackageAddress(BasketsPath)

	// Alice claims tokens and approves the vault realm.
	testing.SetOriginCaller(alice)
	Faucet(cross(cur), "mMSFT")
	Approve(cross(cur), "mMSFT", vault, 500)
	uassert.Equal(t, int64(500), Allowance("mMSFT", alice, vault))

	// The baskets realm pulls alice's allowance through the registry,
	// exactly as it will at deposit time.
	testing.SetRealm(testing.NewCodeRealm(BasketsPath))
	token := grc20reg.MustGet(TokenKey("mMSFT"))
	spender := token.RealmTeller(0, cur)
	uassert.NoError(t, spender.TransferFrom(0, cur, alice, vault, 200))

	uassert.Equal(t, int64(300), Allowance("mMSFT", alice, vault))
	uassert.Equal(t, int64(200), BalanceOf("mMSFT", vault))
	uassert.Equal(t, int64(FaucetAmount-200), BalanceOf("mMSFT", alice))
}

func TestTransferFromSpendsAllowance(cur realm, t *testing.T) {
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")
	dave := testutils.TestAddress("dave")

	testing.SetOriginCaller(bob)
	Faucet(cross(cur), "mNVDA")
	Approve(cross(cur), "mNVDA", dave, 400)

	testing.SetOriginCaller(dave)
	TransferFrom(cross(cur), "mNVDA", bob, carol, 150)
	uassert.Equal(t, int64(250), Allowance("mNVDA", bob, dave))
	uassert.Equal(t, int64(150), BalanceOf("mNVDA", carol))
	uassert.Equal(t, int64(FaucetAmount-150), BalanceOf("mNVDA", bob))
}

func TestViewsRejectUnknownSymbol(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	// Views are plain (non-crossing) functions: a bad symbol is a panic,
	// not an abort.
	uassert.PanicsContains(t, cur, "unknown symbol", func() { BalanceOf("mBTC", alice) })
	uassert.PanicsContains(t, cur, "unknown symbol", func() { Allowance("mBTC", alice, alice) })
	uassert.PanicsContains(t, cur, "unknown symbol", func() { TotalSupply("mBTC") })
	uassert.PanicsContains(t, cur, "unknown symbol", func() { TokenKey("mBTC") })
}

func TestRenderHome(cur realm, t *testing.T) {
	page := Render("")
	for _, s := range specs {
		uassert.True(t, strings.Contains(page, s.symbol), "page should list "+s.symbol)
		uassert.True(t, strings.Contains(page, TokenKey(s.symbol)), "page should show the key of "+s.symbol)
	}
	uassert.True(t, strings.Contains(page, "faucet"), "page should explain the faucet")
	uassert.True(t, strings.Contains(page, "500"), "page should state the cooldown")
	uassert.True(t, strings.Contains(page, BasketsPath), "page should link the baskets vault")
	uassert.True(t, strings.Contains(page, "0.000000"), "page should format amounts with 6 decimals")
	uassert.True(t, strings.Contains(page, "--func Approve"), "page should show the approve command")
}

func TestRenderNotFound(cur realm, t *testing.T) {
	page := Render("anything/else")
	uassert.True(t, strings.Contains(page, "not found"))
	uassert.False(t, strings.Contains(page, "Get tokens"))
}

func TestRenderCommandLinks(cur realm, t *testing.T) {
	page := Render("")
	vault := chain.PackageAddress(BasketsPath).String()
	for _, want := range []string{
		"$help&func=Faucet", "symbol=mAAPL", "symbol=mTSLA",
		"$help&func=Approve", "spender=" + vault, "amount=1000000000",
		"$help&func=Transfer",
	} {
		uassert.True(t, strings.Contains(page, want), "page should contain "+want)
	}
}
