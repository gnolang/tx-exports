package erase_launchpad_v2

import (
	"strconv"
	"strings"
	"testing"

	"chain"
	"chain/banker"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func launchAddr() address {
	return chain.PackageAddress("gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/erase_launchpad_v2")
}

func gnotBalance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

// resetState wipes all launchpad state (tests share one package
// instance) and sets the keeper.
func resetState(keeperAddr address) {
	keeper = keeperAddr
	nextID = 1
	tokens = make(map[string]*Token)
	order = nil
	balances = make(map[string]map[address]int64)
	platformFees = 0
	trades = nil
	totalTrades = 0
	totalVolume = 0
	totalFees = 0
}

// createAs launches a token as user, mirroring the creation fee
// receipt on the realm (see tavern_swap_test.go: SetOriginSend alone
// does not credit the realm in tests).
func createAs(cur realm, user address, name, symbol, desc, image string) string {
	testing.IssueCoins(launchAddr(), chain.Coins{{Denom: "ugnot", Amount: creationFee}})
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: creationFee}})
	return CreateToken(cross(cur), name, symbol, desc, image)
}

func createAsWithFee(cur realm, user address, name, symbol, desc string, fee int64) string {
	testing.IssueCoins(launchAddr(), chain.Coins{{Denom: "ugnot", Amount: fee}})
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: fee}})
	return CreateToken(cross(cur), name, symbol, desc, "")
}

// buyAs buys amountIn ugnot of token id as user and returns tokens out.
func buyAs(cur realm, user address, id string, amountIn, minOut int64) int64 {
	testing.IssueCoins(launchAddr(), chain.Coins{{Denom: "ugnot", Amount: amountIn}})
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amountIn}})
	return Buy(cross(cur), id, minOut)
}

// sellAs sells amountIn tokens of id as user and returns net GNOT out.
func sellAs(cur realm, user address, id string, amountIn, minOut int64) int64 {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	return Sell(cross(cur), id, amountIn, minOut)
}

func setImageAs(cur realm, user address, id, image string) {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	SetImage(cross(cur), id, image)
}

func clearImageAs(cur realm, user address, id string) {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	ClearImage(cross(cur), id)
}

func claimCreatorAs(cur realm, user address, id string) int64 {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	return ClaimCreatorFees(cross(cur), id)
}

func claimPlatformAs(cur realm, user address) int64 {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	return ClaimPlatformFees(cross(cur))
}

// tokenFields splits a GetToken line into its pipe-delimited fields.
func tokenFields(t *testing.T, id string) []string {
	parts := strings.Split(GetToken(id), "|")
	uassert.Equal(t, 16, len(parts))
	return parts
}

func TestCreateToken(cur realm, t *testing.T) {
	keeperAddr := testutils.TestAddress("lp-keeper")
	resetState(keeperAddr)
	alice := testutils.TestAddress("lp-alice")

	id := createAs(cur, alice, "Erase Coin", "ERASE", "The first token on Erase Launchpad.", "")
	uassert.Equal(t, "1", id)
	uassert.Equal(t, int64(1), TokenCount())
	uassert.Equal(t, keeperAddr, Keeper())
	uassert.Equal(t, int64(10000), PlatformFees())

	// Initial curve state: nothing bought yet.
	tok := mustToken(id)
	uassert.Equal(t, "Erase Coin", tok.Name)
	uassert.Equal(t, "ERASE", tok.Symbol)
	uassert.Equal(t, alice, tok.Creator)
	uassert.Equal(t, "", tok.ImageURL)
	uassert.Equal(t, int64(0), tok.PoolGnot)
	uassert.Equal(t, int64(1000000000), tok.TokenReserve)
	uassert.Equal(t, int64(30000), Price(id))
	uassert.Equal(t, int64(30000000), MarketCap(id))
	uassert.Equal(t, int64(0), BalanceOf(id, alice))

	// GetToken line parses: id, name, symbol, price, market cap.
	f := tokenFields(t, id)
	uassert.Equal(t, "1", f[0])
	uassert.Equal(t, "Erase Coin", f[1])
	uassert.Equal(t, "ERASE", f[2])
	uassert.Equal(t, "30000", f[8])
	uassert.Equal(t, "30000000", f[9])
	uassert.Equal(t, "30000", f[14]) // price history starts with the initial price
	uassert.Equal(t, "", f[15])      // no image at launch
}

func TestCreateValidation(cur realm, t *testing.T) {
	keeperAddr := testutils.TestAddress("lp-keeper2")
	resetState(keeperAddr)
	alice := testutils.TestAddress("lp-alice2")

	// Empty name.
	uassert.AbortsWithMessage(t, cur, "name must be 1-32 characters", func() {
		createAs(cur, alice, "", "ABC", "desc", "")
	})
	// Symbol too long.
	uassert.AbortsWithMessage(t, cur, "symbol must be 1-8 characters", func() {
		createAs(cur, alice, "Name", "TOOLONGSYM", "desc", "")
	})
	// Symbol with a bad character.
	uassert.AbortsWithMessage(t, cur, "symbol must be letters and digits only", func() {
		createAs(cur, alice, "Name", "AB-CD", "desc", "")
	})
	// Description too long.
	uassert.AbortsWithMessage(t, cur, "description must be at most 280 characters", func() {
		createAs(cur, alice, "Name", "ABC", strings.Repeat("x", 281), "")
	})
	// Pipe character is rejected (it would break the GetToken format).
	uassert.AbortsWithMessage(t, cur, "name, symbol and description must not contain | or newlines", func() {
		createAs(cur, alice, "Na|me", "ABC", "desc", "")
	})
	// Wrong creation fee.
	uassert.AbortsWithMessage(t, cur, "send exactly 10000 ugnot (0.01 GNOT) to launch a token", func() {
		createAsWithFee(cur, alice, "Name", "ABC", "desc", 5000)
	})

	// Duplicate symbol (case-insensitive: stored uppercased).
	createAs(cur, alice, "Erase Coin", "erase", "first", "")
	uassert.AbortsWithMessage(t, cur, "symbol is already taken", func() {
		createAs(cur, alice, "Other Coin", "ERASE", "second", "")
	})
	uassert.Equal(t, int64(1), TokenCount())
}

func TestBuyMath(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("lp-keeper3"))
	alice := testutils.TestAddress("lp-alice3")
	bob := testutils.TestAddress("lp-bob3")
	createAs(cur, alice, "Erase Coin", "ERASE", "desc", "")

	// Buy 1 GNOT. Exact numbers verified independently in Python:
	// fee 10,000 (5,000 creator + 5,000 platform), 990,000 into the
	// curve, 31,945,788 tokens out.
	got := buyAs(cur, bob, "1", 1000000, 0)
	uassert.Equal(t, int64(31945788), got)
	uassert.Equal(t, int64(31945788), BalanceOf("1", bob))

	tok := mustToken("1")
	uassert.Equal(t, int64(990000), tok.PoolGnot)
	uassert.Equal(t, int64(968054212), tok.TokenReserve)
	uassert.Equal(t, int64(5000), tok.CreatorFees)
	uassert.Equal(t, int64(15000), PlatformFees()) // 10,000 creation + 5,000 trade
	uassert.Equal(t, int64(32012), Price("1"))
	uassert.Equal(t, int64(32012669), MarketCap("1"))
	uassert.Equal(t, int64(1), tok.Trades)
	uassert.Equal(t, int64(1000000), tok.VolumeGnot)

	// Quote matches the real buy.
	out, fee := QuoteBuy("1", 1000000)
	uassert.Equal(t, int64(29967907), out) // second buy costs more (price moved up)
	uassert.Equal(t, int64(10000), fee)

	// Stats.
	tokensN, trades, volume, fees := Stats()
	uassert.Equal(t, int64(1), tokensN)
	uassert.Equal(t, int64(1), trades)
	uassert.Equal(t, int64(1000000), volume)
	uassert.Equal(t, int64(20000), fees) // creation 10,000 + trade 10,000
}

func TestBuyValidation(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("lp-keeper4"))
	alice := testutils.TestAddress("lp-alice4")
	bob := testutils.TestAddress("lp-bob4")
	createAs(cur, alice, "Erase Coin", "ERASE", "desc", "")

	// Below the minimum buy.
	uassert.AbortsWithMessage(t, cur, "buy between 1000 and 1000000000 ugnot (0.001-1000 GNOT)", func() {
		buyAs(cur, bob, "1", 999, 0)
	})
	// Slippage: minOut above what the curve returns.
	uassert.AbortsWithMessage(t, cur, "slippage: output below minOut", func() {
		buyAs(cur, bob, "1", 1000000, 31945789)
	})
	// Unknown token.
	uassert.AbortsWithMessage(t, cur, "token not found", func() {
		buyAs(cur, bob, "99", 1000000, 0)
	})
	uassert.Equal(t, int64(0), BalanceOf("1", bob))
}

func TestSellMath(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("lp-keeper5"))
	alice := testutils.TestAddress("lp-alice5")
	bob := testutils.TestAddress("lp-bob5")
	createAs(cur, alice, "Erase Coin", "ERASE", "desc", "")
	bought := buyAs(cur, bob, "1", 1000000, 0)
	uassert.Equal(t, int64(31945788), bought)

	// Sell half the tokens. Exact numbers verified independently:
	// gross 503,034, fee 5,030 (2,515 creator + 2,515 platform),
	// net 498,004.
	half := bought / 2
	bobBefore := gnotBalance(bob)
	net := sellAs(cur, bob, "1", half, 0)
	uassert.Equal(t, int64(498004), net)
	uassert.Equal(t, int64(498004), gnotBalance(bob)-bobBefore)
	uassert.Equal(t, half, BalanceOf("1", bob))

	tok := mustToken("1")
	uassert.Equal(t, int64(486966), tok.PoolGnot)
	uassert.Equal(t, int64(984027106), tok.TokenReserve)
	uassert.Equal(t, int64(7515), tok.CreatorFees) // 5,000 buy + 2,515 sell
	uassert.Equal(t, int64(30981), Price("1"))
	uassert.Equal(t, int64(2), tok.Trades)

	// Quote matches the real sell (state is now post-sell-half:
	// pool 486,966, reserve 984,027,106, so 1,000 tokens quote 30).
	gross, fee, netQ := QuoteSell("1", 1000)
	uassert.Equal(t, int64(30), gross)
	uassert.Equal(t, int64(0), fee)
	uassert.Equal(t, int64(30), netQ)
}

func TestSellValidation(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("lp-keeper6"))
	alice := testutils.TestAddress("lp-alice6")
	bob := testutils.TestAddress("lp-bob6")
	createAs(cur, alice, "Erase Coin", "ERASE", "desc", "")
	buyAs(cur, bob, "1", 1000000, 0)

	// More than the balance.
	uassert.AbortsWithMessage(t, cur, "not enough tokens to sell", func() {
		sellAs(cur, bob, "1", 31945789, 0)
	})
	// Slippage: minOut above the net out.
	uassert.AbortsWithMessage(t, cur, "slippage: output below minOut", func() {
		sellAs(cur, bob, "1", 1000, 33)
	})
	uassert.Equal(t, int64(31945788), BalanceOf("1", bob))
}

func TestRoundTrip(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("lp-keeper7"))
	alice := testutils.TestAddress("lp-alice7")
	bob := testutils.TestAddress("lp-bob7")
	createAs(cur, alice, "Erase Coin", "ERASE", "desc", "")
	bought := buyAs(cur, bob, "1", 1000000, 0)

	// Sell everything back. Exact numbers verified independently:
	// gross 989,999, fee 9,899, net 980,100 — the 1 GNOT round trip
	// costs exactly the two 1% fees (2%), nothing else.
	bobBefore := gnotBalance(bob)
	net := sellAs(cur, bob, "1", bought, 0)
	uassert.Equal(t, int64(980100), net)
	uassert.Equal(t, int64(980100), gnotBalance(bob)-bobBefore)
	uassert.Equal(t, int64(0), BalanceOf("1", bob))

	tok := mustToken("1")
	// 1 ugnot of truncation dust stays in the pool: the sell's
	// getAmountOut rounds down (gross 989,999 vs 990,000 in).
	uassert.Equal(t, int64(1), tok.PoolGnot)
	uassert.Equal(t, int64(1000000000), tok.TokenReserve)
	uassert.Equal(t, int64(30000), Price("1")) // price is back at launch
}

func TestPriceRises(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("lp-keeper8"))
	alice := testutils.TestAddress("lp-alice8")
	bob := testutils.TestAddress("lp-bob8")
	createAs(cur, alice, "Erase Coin", "ERASE", "desc", "")

	// Two identical 1 GNOT buys: the second gets fewer tokens because
	// the first moved the price up (31,945,788 then 29,967,907).
	first := buyAs(cur, bob, "1", 1000000, 0)
	second := buyAs(cur, bob, "1", 1000000, 0)
	uassert.Equal(t, int64(31945788), first)
	uassert.Equal(t, int64(29967907), second)
	uassert.True(t, second < first, "second buy must get fewer tokens")
	uassert.Equal(t, int64(61913695), BalanceOf("1", bob))

	// Price history grew: launch price + 2 trades.
	f := tokenFields(t, "1")
	uassert.Equal(t, "30000,32012,34090", f[14])
}

func TestClaimFees(cur realm, t *testing.T) {
	keeperAddr := testutils.TestAddress("lp-keeper9")
	resetState(keeperAddr)
	alice := testutils.TestAddress("lp-alice9")
	bob := testutils.TestAddress("lp-bob9")
	createAs(cur, alice, "Erase Coin", "ERASE", "desc", "")
	buyAs(cur, bob, "1", 1000000, 0)

	// Non-creator cannot claim creator fees.
	uassert.AbortsWithMessage(t, cur, "only the token creator can claim creator fees", func() {
		claimCreatorAs(cur, bob, "1")
	})
	// Creator claims exactly 5,000.
	aliceBefore := gnotBalance(alice)
	claimed := claimCreatorAs(cur, alice, "1")
	uassert.Equal(t, int64(5000), claimed)
	uassert.Equal(t, int64(5000), gnotBalance(alice)-aliceBefore)
	uassert.Equal(t, int64(0), CreatorFees("1"))
	// Second claim aborts (nothing left).
	uassert.AbortsWithMessage(t, cur, "no creator fees to claim", func() {
		claimCreatorAs(cur, alice, "1")
	})

	// Non-keeper cannot claim platform fees.
	uassert.AbortsWithMessage(t, cur, "only the keeper can claim platform fees", func() {
		claimPlatformAs(cur, bob)
	})
	// Keeper claims exactly 15,000 (10,000 creation + 5,000 trade).
	keeperBefore := gnotBalance(keeperAddr)
	claimed = claimPlatformAs(cur, keeperAddr)
	uassert.Equal(t, int64(15000), claimed)
	uassert.Equal(t, int64(15000), gnotBalance(keeperAddr)-keeperBefore)
	uassert.Equal(t, int64(0), PlatformFees())
}

func TestListAndStats(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("lp-keeper10"))
	alice := testutils.TestAddress("lp-alice10")
	bob := testutils.TestAddress("lp-bob10")
	createAs(cur, alice, "Erase Coin", "ERASE", "first token", "")
	createAs(cur, bob, "Moon Token", "MOON", "second token", "")
	uassert.Equal(t, int64(2), TokenCount())

	// ListTokens is newest first.
	lines := strings.Split(ListTokens(), "\n")
	uassert.Equal(t, 2, len(lines))
	uassert.Equal(t, "2", strings.Split(lines[0], "|")[0])
	uassert.Equal(t, "Moon Token", strings.Split(lines[0], "|")[1])
	uassert.Equal(t, "1", strings.Split(lines[1], "|")[0])

	// A buy on token #2 does not touch token #1.
	buyAs(cur, alice, "2", 1000000, 0)
	uassert.Equal(t, int64(0), BalanceOf("1", alice))
	uassert.Equal(t, int64(31945788), BalanceOf("2", alice))

	tokensN, trades, volume, fees := Stats()
	uassert.Equal(t, int64(2), tokensN)
	uassert.Equal(t, int64(1), trades)
	uassert.Equal(t, int64(1000000), volume)
	uassert.Equal(t, int64(30000), fees) // 2 creations + 1 trade fee
}

func TestBuy100Gnot(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("lp-keeper11"))
	alice := testutils.TestAddress("lp-alice11")
	bob := testutils.TestAddress("lp-bob11")
	createAs(cur, alice, "Erase Coin", "ERASE", "desc", "")

	// A large buy stays exact and in bounds: 100 GNOT in, 1,000,000
	// fee, 767,441,860 tokens out (verified independently in Python).
	got := buyAs(cur, bob, "1", 100000000, 0)
	uassert.Equal(t, int64(767441860), got)
	uassert.Equal(t, int64(99000000), mustToken("1").PoolGnot)
	uassert.Equal(t, int64(232558140), mustToken("1").TokenReserve)
}

func TestRender(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("lp-keeper12"))
	alice := testutils.TestAddress("lp-alice12")
	createAs(cur, alice, "Erase Coin", "ERASE", "desc", "")
	out := Render("")
	uassert.True(t, strings.Contains(out, "Erase Launchpad"), "render names the project")
	uassert.True(t, strings.Contains(out, "Tokens launched: 1"), "render counts tokens")
	uassert.True(t, !strings.Contains(out, "Erase Coin"), "render must not show user-supplied text")
}

func TestTokenImage(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("lp-keeper-img"))
	alice := testutils.TestAddress("lp-alice-img")
	bob := testutils.TestAddress("lp-bob-img")

	// Launch with an image: stored and exposed as GetToken field 15.
	id := createAs(cur, alice, "Erase Coin", "ERASE", "desc", "https://example.com/logo.png")
	uassert.Equal(t, "https://example.com/logo.png", mustToken(id).ImageURL)
	f := tokenFields(t, id)
	uassert.Equal(t, "https://example.com/logo.png", f[15])

	// Creator can change the image.
	setImageAs(cur, alice, id, "https://cdn.example.com/token.webp?x=1")
	uassert.Equal(t, "https://cdn.example.com/token.webp?x=1", mustToken(id).ImageURL)
	// A Vercel Blob URL is accepted too.
	setImageAs(cur, alice, id, "https://abc123.public.blob.vercel-storage.com/logo")
	uassert.Equal(t, "https://abc123.public.blob.vercel-storage.com/logo", mustToken(id).ImageURL)

	// Non-creator cannot set or clear the image.
	uassert.AbortsWithMessage(t, cur, "only the token creator can set its image", func() {
		setImageAs(cur, bob, id, "https://example.com/evil.png")
	})
	uassert.AbortsWithMessage(t, cur, "only the token creator can clear its image", func() {
		clearImageAs(cur, bob, id)
	})
	uassert.Equal(t, "https://abc123.public.blob.vercel-storage.com/logo", mustToken(id).ImageURL)

	// Creator clears it.
	clearImageAs(cur, alice, id)
	uassert.Equal(t, "", mustToken(id).ImageURL)
	uassert.Equal(t, "", tokenFields(t, id)[15])

	// Invalid image URLs are rejected at launch and on SetImage.
	for _, bad := range []string{
		"http://example.com/logo.png",                              // http, not https
		"https://example.com/logo.svg",                             // SVG rejected
		"https://example.com/logo.txt",                             // bad extension
		"https://example.com/logo.png ",                            // trailing whitespace
		"https://example.com/" + strings.Repeat("a", 490) + ".png", // > 500 chars
	} {
		uassert.AbortsWithMessage(t, cur, "image URL must be an https URL up to 500 characters ending in .png, .jpg, .jpeg, .webp or .gif, or a Vercel Blob URL", func() {
			createAs(cur, alice, "Bad Coin", "BAD", "desc", bad)
		})
	}
	uassert.AbortsWithMessage(t, cur, "image URL must be an https URL up to 500 characters ending in .png, .jpg, .jpeg, .webp or .gif, or a Vercel Blob URL", func() {
		setImageAs(cur, alice, id, "http://example.com/logo.png")
	})
	uassert.Equal(t, int64(1), TokenCount())
}

func TestRecentTrades(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("lp-keeper-tr"))
	alice := testutils.TestAddress("lp-alice-tr")
	bob := testutils.TestAddress("lp-bob-tr")
	createAs(cur, alice, "Erase Coin", "ERASE", "desc", "")

	// No trades yet.
	uassert.Equal(t, "", RecentTrades())

	// Buy 1 GNOT, then sell half — exact numbers from TestBuyMath/TestSellMath.
	bought := buyAs(cur, bob, "1", 1000000, 0)
	uassert.Equal(t, int64(31945788), bought)
	half := bought / 2
	net := sellAs(cur, bob, "1", half, 0)
	uassert.Equal(t, int64(498004), net)

	lines := strings.Split(RecentTrades(), "\n")
	uassert.Equal(t, 2, len(lines))
	// Newest first: the sell, then the buy.
	sell := strings.Split(lines[0], "|")
	uassert.Equal(t, 7, len(sell))
	uassert.Equal(t, bob.String(), sell[0])
	uassert.Equal(t, "1", sell[1])
	uassert.Equal(t, "sell", sell[2])
	uassert.Equal(t, "503034", sell[3]) // gross GNOT out, before fee
	uassert.Equal(t, "15972894", sell[4])
	uassert.Equal(t, "30981", sell[5]) // price after the sell
	buy := strings.Split(lines[1], "|")
	uassert.Equal(t, 7, len(buy))
	uassert.Equal(t, bob.String(), buy[0])
	uassert.Equal(t, "1", buy[1])
	uassert.Equal(t, "buy", buy[2])
	uassert.Equal(t, "1000000", buy[3])
	uassert.Equal(t, "31945788", buy[4])
	uassert.Equal(t, "32012", buy[5]) // price after the buy
	// Both trades happened in the test chain: heights parse and match.
	hSell, errSell := strconv.Atoi(sell[6])
	hBuy, errBuy := strconv.Atoi(buy[6])
	uassert.Equal(t, nil, errSell)
	uassert.Equal(t, nil, errBuy)
	uassert.True(t, hSell >= 0, "sell height must be non-negative")
	uassert.Equal(t, hBuy, hSell)
}

func TestTradeRingBuffer(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("lp-keeper-rb"))
	alice := testutils.TestAddress("lp-alice-rb")
	bob := testutils.TestAddress("lp-bob-rb")
	createAs(cur, alice, "Erase Coin", "ERASE", "desc", "")

	// 105 direct recordings: the buffer keeps only the last 100.
	for i := 0; i < 105; i++ {
		recordTrade(bob, "1", "buy", int64(i+1), int64(1000+i))
	}
	uassert.Equal(t, 100, len(trades))
	lines := strings.Split(RecentTrades(), "\n")
	uassert.Equal(t, 100, len(lines))
	// Newest first: the last recording (gnot 105) is first, the
	// 6th recording (gnot 6) is the oldest kept.
	uassert.Equal(t, "105", strings.Split(lines[0], "|")[3])
	uassert.Equal(t, "6", strings.Split(lines[99], "|")[3])
}
