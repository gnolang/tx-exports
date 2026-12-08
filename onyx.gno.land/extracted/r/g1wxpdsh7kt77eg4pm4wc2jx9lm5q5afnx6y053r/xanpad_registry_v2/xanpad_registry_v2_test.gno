package xanpad_registry_v2

import (
	"strconv"
	"strings"
	"testing"

	"chain"
	"chain/banker"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func registryAddr() address {
	return chain.PackageAddress("gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_registry_v2")
}

func gnotBalance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

// resetState wipes all registry state (tests share one package
// instance) and sets the keeper.
func resetState(keeperAddr address) {
	keeper = keeperAddr
	requests = make(map[string]*Request)
	requestOrder = nil
	tokens = make(map[string]*Token)
	tokenOrder = nil
	pools = make(map[string]address)
	stats = make(map[string]*TokenStats)
	trades = nil
	platformFees = 0
	totalTrades = 0
	totalVolume = 0
	totalFees = 0
}

// requestAs files a launch request as user, mirroring the fee
// receipt on the realm (SetOriginSend alone does not credit the
// realm in tests).
func requestAs(cur realm, user address, name, symbol, desc, image string) string {
	testing.IssueCoins(registryAddr(), chain.Coins{{Denom: "ugnot", Amount: creationFee}})
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: creationFee}})
	return RequestLaunch(cross(cur), name, symbol, desc, image)
}

func requestAsWithFee(cur realm, user address, name, symbol, desc string, fee int64) string {
	testing.IssueCoins(registryAddr(), chain.Coins{{Denom: "ugnot", Amount: fee}})
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: fee}})
	return RequestLaunch(cross(cur), name, symbol, desc, "")
}

func cancelAs(cur realm, user address, symbol string) {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	CancelRequest(cross(cur), symbol)
}

// registerPoolAs registers a pool for a symbol with the frame set
// to the pool's code realm (testing.NewCodeRealm), exactly as the
// pool's init does cross-realm on-chain.
func registerPoolAs(cur realm, poolPath, symbol string) {
	testing.SetRealm(testing.NewCodeRealm(poolPath))
	RegisterPool(cross(cur), symbol)
}

func registerTokenAs(cur realm, keeperAddr address, symbol, tokenPath, poolPath string) string {
	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	testing.SetOriginSend(chain.Coins{})
	return RegisterToken(cross(cur), symbol, tokenPath, poolPath)
}

func setPoolAs(cur realm, keeperAddr address, symbol, poolPath string) {
	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	testing.SetOriginSend(chain.Coins{})
	SetPool(cross(cur), symbol, poolPath)
}

// recordTradeAs pushes a trade with the frame set to the pool's
// code realm, exactly as the pool does cross-realm on-chain. It
// also credits the platform fee to the registry, mirroring the
// pool's on-chain forwarding (sendGnot to the registry) so a
// later ClaimPlatformFees has the funds to pay out.
func recordTradeAs(cur realm, poolPath, symbol, side string, trader address, gnotAmount, tokenAmount, priceMicro, creatorFee, platformFee, poolGnot, tokenReserve int64) {
	testing.IssueCoins(registryAddr(), chain.Coins{{Denom: "ugnot", Amount: platformFee}})
	testing.SetRealm(testing.NewCodeRealm(poolPath))
	RecordTrade(cross(cur), symbol, side, trader, gnotAmount, tokenAmount, priceMicro, creatorFee, platformFee, poolGnot, tokenReserve)
}

func claimPlatformAs(cur realm, user address) int64 {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	return ClaimPlatformFees(cross(cur))
}

func setImageAs(cur realm, user address, symbol, image string) {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	SetImage(cross(cur), symbol, image)
}

func clearImageAs(cur realm, user address, symbol string) {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	ClearImage(cross(cur), symbol)
}

// tokenFields splits a GetToken line into its pipe-delimited fields.
func tokenFields(t *testing.T, symbol string) []string {
	parts := strings.Split(GetToken(symbol), "|")
	uassert.Equal(t, 17, len(parts))
	return parts
}

func TestRequestLaunch(cur realm, t *testing.T) {
	keeperAddr := testutils.TestAddress("reg-keeper")
	resetState(keeperAddr)
	alice := testutils.TestAddress("reg-alice")

	sym := requestAs(cur, alice, "Xanpad Coin", "XAN", "The first Xanpad token.", "")
	uassert.Equal(t, "XAN", sym)
	uassert.Equal(t, int64(1), RequestCount())
	uassert.Equal(t, int64(0), TokenCount())
	// The fee is NOT counted as platform fees until fulfillment.
	uassert.Equal(t, int64(0), PlatformFees())

	f := strings.Split(GetRequest("XAN"), "|")
	uassert.Equal(t, 7, len(f))
	uassert.Equal(t, "XAN", f[0])
	uassert.Equal(t, "Xanpad Coin", f[1])
	uassert.Equal(t, "The first Xanpad token.", f[2])
	uassert.Equal(t, alice.String(), f[3])
	uassert.Equal(t, "pending", f[5])
	uassert.Equal(t, "", f[6])

	// ListRequests shows the pending request.
	lines := strings.Split(ListRequests(), "\n")
	uassert.Equal(t, 1, len(lines))
	uassert.Equal(t, "XAN", strings.Split(lines[0], "|")[0])
}

func TestRequestValidation(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("reg-keeper2"))
	alice := testutils.TestAddress("reg-alice2")

	uassert.AbortsWithMessage(t, cur, "name must be 1-32 characters", func() {
		requestAs(cur, alice, "", "ABC", "desc", "")
	})
	uassert.AbortsWithMessage(t, cur, "symbol must be 1-8 characters", func() {
		requestAs(cur, alice, "Name", "TOOLONGSYM", "desc", "")
	})
	uassert.AbortsWithMessage(t, cur, "symbol must be letters and digits only", func() {
		requestAs(cur, alice, "Name", "AB-CD", "desc", "")
	})
	uassert.AbortsWithMessage(t, cur, "description must be at most 280 characters", func() {
		requestAs(cur, alice, "Name", "ABC", strings.Repeat("x", 281), "")
	})
	uassert.AbortsWithMessage(t, cur, "name, symbol and description must not contain | or newlines", func() {
		requestAs(cur, alice, "Na|me", "ABC", "desc", "")
	})
	uassert.AbortsWithMessage(t, cur, "image URL must be an https URL up to 500 characters ending in .png, .jpg, .jpeg, .webp or .gif, or a Vercel Blob URL", func() {
		requestAs(cur, alice, "Name", "ABC", "desc", "http://example.com/logo.png")
	})
	uassert.AbortsWithMessage(t, cur, "send exactly 15000000 ugnot (15 GNOT) to request a launch", func() {
		requestAsWithFee(cur, alice, "Name", "ABC", "desc", 5000)
	})

	// Duplicate pending request (case-insensitive: stored uppercased).
	requestAs(cur, alice, "Xanpad Coin", "xan", "first", "")
	uassert.AbortsWithMessage(t, cur, "symbol already has a pending launch request", func() {
		requestAs(cur, alice, "Other Coin", "XAN", "second", "")
	})
	uassert.Equal(t, int64(1), RequestCount())
}

func TestCancelRequest(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("reg-keeper3"))
	alice := testutils.TestAddress("reg-alice3")
	bob := testutils.TestAddress("reg-bob3")

	requestAs(cur, alice, "Xanpad Coin", "XAN", "desc", "")

	// Non-creator cannot cancel.
	uassert.AbortsWithMessage(t, cur, "only the request creator can cancel it", func() {
		cancelAs(cur, bob, "XAN")
	})
	uassert.Equal(t, int64(1), RequestCount())

	// Creator cancels and is refunded exactly the creation fee.
	aliceBefore := gnotBalance(alice)
	cancelAs(cur, alice, "XAN")
	uassert.Equal(t, int64(15000000), gnotBalance(alice)-aliceBefore)
	uassert.Equal(t, int64(0), RequestCount())
	uassert.Equal(t, "cancelled", strings.Split(GetRequest("XAN"), "|")[5])
	uassert.Equal(t, "", ListRequests())

	// A cancelled request cannot be cancelled again, and its symbol
	// is free for a new request.
	uassert.AbortsWithMessage(t, cur, "only a pending request can be cancelled", func() {
		cancelAs(cur, alice, "XAN")
	})
	requestAs(cur, bob, "Xanpad Coin Two", "XAN", "second", "")
	uassert.Equal(t, int64(1), RequestCount())
}

func TestRegisterToken(cur realm, t *testing.T) {
	keeperAddr := testutils.TestAddress("reg-keeper4")
	resetState(keeperAddr)
	alice := testutils.TestAddress("reg-alice4")
	bob := testutils.TestAddress("reg-bob4")

	requestAs(cur, alice, "Xanpad Coin", "XAN", "The first Xanpad token.", "https://example.com/xan.png")
	poolPath := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_pool_xan"
	tokenPath := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_token_xan"

	// No pool registered yet.
	uassert.AbortsWithMessage(t, cur, "no pool registered for symbol", func() {
		registerTokenAs(cur, keeperAddr, "XAN", tokenPath, poolPath)
	})

	// The pool self-registers (code realm at the pool path).
	registerPoolAs(cur, poolPath, "XAN")
	uassert.Equal(t, chain.PackageAddress(poolPath), PoolAddress("XAN"))

	// Non-keeper cannot register.
	uassert.AbortsWithMessage(t, cur, "only the keeper can register a token", func() {
		registerTokenAs(cur, bob, "XAN", tokenPath, poolPath)
	})

	// Wrong pool path is rejected (integrity check).
	uassert.AbortsWithMessage(t, cur, "pool path does not match the registered pool", func() {
		registerTokenAs(cur, keeperAddr, "XAN", tokenPath, "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_pool_other")
	})

	// The keeper can override the pool registration (SetPool).
	otherPool := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_pool_other"
	setPoolAs(cur, keeperAddr, "XAN", otherPool)
	uassert.Equal(t, chain.PackageAddress(otherPool), PoolAddress("XAN"))
	setPoolAs(cur, keeperAddr, "XAN", poolPath)
	uassert.Equal(t, chain.PackageAddress(poolPath), PoolAddress("XAN"))

	sym := registerTokenAs(cur, keeperAddr, "XAN", tokenPath, poolPath)
	uassert.Equal(t, "XAN", sym)
	uassert.Equal(t, int64(1), TokenCount())
	uassert.Equal(t, int64(0), RequestCount())
	// The creation fee becomes platform fees only now.
	uassert.Equal(t, int64(15000000), PlatformFees())

	// GetToken: 17 fields, launch defaults (no trades yet).
	f := tokenFields(t, "XAN")
	uassert.Equal(t, "XAN", f[0])
	uassert.Equal(t, "Xanpad Coin", f[1])
	uassert.Equal(t, "The first Xanpad token.", f[2])
	uassert.Equal(t, alice.String(), f[3])
	uassert.Equal(t, "0", f[5])          // poolGnot
	uassert.Equal(t, "1000000000", f[6]) // tokenReserve
	uassert.Equal(t, "30000", f[7])      // priceMicro
	uassert.Equal(t, "30000000", f[8])   // marketCap
	uassert.Equal(t, "0", f[9])          // trades
	uassert.Equal(t, "0", f[10])         // volume
	uassert.Equal(t, "0", f[11])         // traders
	uassert.Equal(t, "0", f[12])         // creatorFees
	uassert.Equal(t, "30000", f[13])     // price history
	uassert.Equal(t, "https://example.com/xan.png", f[14])
	uassert.Equal(t, tokenPath, f[15])
	uassert.Equal(t, poolPath, f[16])

	// A fulfilled request cannot be registered twice.
	uassert.AbortsWithMessage(t, cur, "request is not pending", func() {
		registerTokenAs(cur, keeperAddr, "XAN", tokenPath, poolPath)
	})
	// A new request for a launched symbol is rejected.
	uassert.AbortsWithMessage(t, cur, "symbol is already launched", func() {
		requestAs(cur, bob, "Xanpad Coin", "XAN", "again", "")
	})
}

func TestRecordTrade(cur realm, t *testing.T) {
	keeperAddr := testutils.TestAddress("reg-keeper5")
	resetState(keeperAddr)
	alice := testutils.TestAddress("reg-alice5")
	bob := testutils.TestAddress("reg-bob5")

	requestAs(cur, alice, "Xanpad Coin", "XAN", "desc", "")
	poolPath := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_pool_xan"
	tokenPath := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_token_xan"
	registerPoolAs(cur, poolPath, "XAN")
	registerTokenAs(cur, keeperAddr, "XAN", tokenPath, poolPath)

	// No trades yet.
	uassert.Equal(t, "", RecentTrades())
	tokensN, tradesN, volume, fees := Stats()
	uassert.Equal(t, int64(1), tokensN)
	uassert.Equal(t, int64(0), tradesN)
	uassert.Equal(t, int64(0), volume)
	uassert.Equal(t, int64(15000000), fees) // creation fee only

	// A buy push: 1 GNOT in, 31,945,788 whole tokens out, fee 10,000
	// (5,000 creator + 5,000 platform), price 32,012 after.
	recordTradeAs(cur, poolPath, "XAN", "buy", bob, 1000000, 31945788, 32012, 5000, 5000, 990000, 968054212)
	// A sell push: half back, gross 503,034, fee 5,030, price 30,981.
	recordTradeAs(cur, poolPath, "XAN", "sell", bob, 503034, 15972894, 30981, 2515, 2515, 486966, 984027106)

	f := tokenFields(t, "XAN")
	uassert.Equal(t, "486966", f[5])    // poolGnot
	uassert.Equal(t, "984027106", f[6]) // tokenReserve
	uassert.Equal(t, "30981", f[7])     // priceMicro
	uassert.Equal(t, "30981000", f[8])  // marketCap
	uassert.Equal(t, "2", f[9])         // trades
	uassert.Equal(t, "1503034", f[10])  // volume
	uassert.Equal(t, "1", f[11])        // traders (bob only)
	uassert.Equal(t, "7515", f[12])     // creatorFees
	uassert.Equal(t, "30000,32012,30981", f[13])

	tokensN, tradesN, volume, fees = Stats()
	uassert.Equal(t, int64(1), tokensN)
	uassert.Equal(t, int64(2), tradesN)
	uassert.Equal(t, int64(1503034), volume)
	uassert.Equal(t, int64(15015030), fees)           // 15,000,000 creation + 10,000 buy + 5,030 sell
	uassert.Equal(t, int64(15007515), PlatformFees()) // 15,000,000 creation + 5,000 buy + 2,515 sell

	// RecentTrades: newest first, 7 fields per line.
	lines := strings.Split(RecentTrades(), "\n")
	uassert.Equal(t, 2, len(lines))
	sell := strings.Split(lines[0], "|")
	uassert.Equal(t, 7, len(sell))
	uassert.Equal(t, bob.String(), sell[0])
	uassert.Equal(t, "XAN", sell[1])
	uassert.Equal(t, "sell", sell[2])
	uassert.Equal(t, "503034", sell[3])
	uassert.Equal(t, "15972894", sell[4])
	uassert.Equal(t, "30981", sell[5])
	buy := strings.Split(lines[1], "|")
	uassert.Equal(t, "buy", buy[2])
	uassert.Equal(t, "1000000", buy[3])
	uassert.Equal(t, "31945788", buy[4])
	uassert.Equal(t, "32012", buy[5])
}

func TestRecordTradeAuth(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("reg-keeper6"))
	alice := testutils.TestAddress("reg-alice6")
	poolPath := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_pool_xan"

	// A user calling RecordTrade directly is rejected (not a realm).
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "RecordTrade must be called by a realm (the pool)", func() {
		RecordTrade(cross(cur), "XAN", "buy", alice, 1000000, 1, 30000, 0, 0, 0, 1000000000)
	})

	// A realm that is not the registered pool is rejected.
	requestAs(cur, alice, "Xanpad Coin", "XAN", "desc", "")
	registerPoolAs(cur, poolPath, "XAN")
	otherPool := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_pool_other"
	uassert.AbortsWithMessage(t, cur, "caller is not the registered pool for symbol", func() {
		recordTradeAs(cur, otherPool, "XAN", "buy", alice, 1000000, 1, 30000, 0, 0, 0, 1000000000)
	})
	// A push for an unknown symbol is rejected too.
	uassert.AbortsWithMessage(t, cur, "caller is not the registered pool for symbol", func() {
		recordTradeAs(cur, poolPath, "NOPE", "buy", alice, 1000000, 1, 30000, 0, 0, 0, 1000000000)
	})

	// A second pool registration for the same symbol is rejected.
	uassert.AbortsWithMessage(t, cur, "pool already registered for symbol", func() {
		registerPoolAs(cur, poolPath, "XAN")
	})

	// A user calling RegisterPool is rejected.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "RegisterPool must be called by a realm (the pool itself)", func() {
		RegisterPool(cross(cur), "OTHER")
	})
}

func TestTradeRingBuffer(cur realm, t *testing.T) {
	resetState(testutils.TestAddress("reg-keeper7"))
	alice := testutils.TestAddress("reg-alice7")
	poolPath := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_pool_xan"
	requestAs(cur, alice, "Xanpad Coin", "XAN", "desc", "")
	registerPoolAs(cur, poolPath, "XAN")

	// 105 direct pushes: the buffer keeps only the last 100.
	for i := 0; i < 105; i++ {
		recordTradeAs(cur, poolPath, "XAN", "buy", alice, int64(i+1), 1000, 30000, 0, 0, 0, 1000000000)
	}
	uassert.Equal(t, 100, len(trades))
	lines := strings.Split(RecentTrades(), "\n")
	uassert.Equal(t, 100, len(lines))
	uassert.Equal(t, "105", strings.Split(lines[0], "|")[3])
	uassert.Equal(t, "6", strings.Split(lines[99], "|")[3])

	// Price history is capped at 50 points.
	st := stats["XAN"]
	uassert.Equal(t, 50, len(st.PriceHistory))
}

func TestClaimPlatformFees(cur realm, t *testing.T) {
	keeperAddr := testutils.TestAddress("reg-keeper8")
	resetState(keeperAddr)
	alice := testutils.TestAddress("reg-alice8")
	bob := testutils.TestAddress("reg-bob8")

	requestAs(cur, alice, "Xanpad Coin", "XAN", "desc", "")
	poolPath := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_pool_xan"
	tokenPath := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_token_xan"
	registerPoolAs(cur, poolPath, "XAN")
	registerTokenAs(cur, keeperAddr, "XAN", tokenPath, poolPath)
	recordTradeAs(cur, poolPath, "XAN", "buy", bob, 1000000, 31945788, 32012, 5000, 5000, 990000, 968054212)

	// Non-keeper cannot claim.
	uassert.AbortsWithMessage(t, cur, "only the keeper can claim platform fees", func() {
		claimPlatformAs(cur, bob)
	})
	// Keeper claims exactly 15,005,000 (15,000,000 creation + 5,000 trade).
	keeperBefore := gnotBalance(keeperAddr)
	claimed := claimPlatformAs(cur, keeperAddr)
	uassert.Equal(t, int64(15005000), claimed)
	uassert.Equal(t, int64(15005000), gnotBalance(keeperAddr)-keeperBefore)
	uassert.Equal(t, int64(0), PlatformFees())
	// Second claim aborts (nothing left).
	uassert.AbortsWithMessage(t, cur, "no platform fees to claim", func() {
		claimPlatformAs(cur, keeperAddr)
	})
}

func TestSetImage(cur realm, t *testing.T) {
	keeperAddr := testutils.TestAddress("reg-keeper9")
	resetState(keeperAddr)
	alice := testutils.TestAddress("reg-alice9")
	bob := testutils.TestAddress("reg-bob9")

	requestAs(cur, alice, "Xanpad Coin", "XAN", "desc", "")
	poolPath := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_pool_xan"
	tokenPath := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_token_xan"
	registerPoolAs(cur, poolPath, "XAN")
	registerTokenAs(cur, keeperAddr, "XAN", tokenPath, poolPath)

	// Creator sets the image.
	setImageAs(cur, alice, "XAN", "https://cdn.example.com/token.webp?x=1")
	uassert.Equal(t, "https://cdn.example.com/token.webp?x=1", tokenFields(t, "XAN")[14])
	// A Vercel Blob URL is accepted too.
	setImageAs(cur, alice, "XAN", "https://abc123.public.blob.vercel-storage.com/logo")
	uassert.Equal(t, "https://abc123.public.blob.vercel-storage.com/logo", tokenFields(t, "XAN")[14])

	// Non-creator cannot set or clear the image.
	uassert.AbortsWithMessage(t, cur, "only the token creator can set its image", func() {
		setImageAs(cur, bob, "XAN", "https://example.com/evil.png")
	})
	uassert.AbortsWithMessage(t, cur, "only the token creator can clear its image", func() {
		clearImageAs(cur, bob, "XAN")
	})
	uassert.Equal(t, "https://abc123.public.blob.vercel-storage.com/logo", tokenFields(t, "XAN")[14])

	// Creator clears it.
	clearImageAs(cur, alice, "XAN")
	uassert.Equal(t, "", tokenFields(t, "XAN")[14])

	// Invalid image URLs are rejected.
	uassert.AbortsWithMessage(t, cur, "image URL must be an https URL up to 500 characters ending in .png, .jpg, .jpeg, .webp or .gif, or a Vercel Blob URL", func() {
		setImageAs(cur, alice, "XAN", "http://example.com/logo.png")
	})
}

func TestListTokensOrder(cur realm, t *testing.T) {
	keeperAddr := testutils.TestAddress("reg-keeper10")
	resetState(keeperAddr)
	alice := testutils.TestAddress("reg-alice10")
	bob := testutils.TestAddress("reg-bob10")

	requestAs(cur, alice, "First Coin", "ONE", "first", "")
	requestAs(cur, bob, "Second Coin", "TWO", "second", "")
	poolOne := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_pool_one"
	poolTwo := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_pool_two"
	registerPoolAs(cur, poolOne, "ONE")
	registerPoolAs(cur, poolTwo, "TWO")
	registerTokenAs(cur, keeperAddr, "ONE", "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_token_one", poolOne)
	registerTokenAs(cur, keeperAddr, "TWO", "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_token_two", poolTwo)

	// ListTokens is newest first.
	lines := strings.Split(ListTokens(), "\n")
	uassert.Equal(t, 2, len(lines))
	uassert.Equal(t, "TWO", strings.Split(lines[0], "|")[0])
	uassert.Equal(t, "ONE", strings.Split(lines[1], "|")[0])

	// ListRequests is empty now (both fulfilled).
	uassert.Equal(t, "", ListRequests())
	uassert.Equal(t, int64(0), RequestCount())
	uassert.Equal(t, int64(2), TokenCount())
}

func TestRender(cur realm, t *testing.T) {
	keeperAddr := testutils.TestAddress("reg-keeper11")
	resetState(keeperAddr)
	alice := testutils.TestAddress("reg-alice11")
	requestAs(cur, alice, "Xanpad Coin", "XAN", "desc", "")
	poolPath := "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_pool_xan"
	registerPoolAs(cur, poolPath, "XAN")
	registerTokenAs(cur, keeperAddr, "XAN", "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_token_xan", poolPath)

	out := Render("")
	uassert.True(t, strings.Contains(out, "Xanpad Registry"), "render names the project")
	uassert.True(t, strings.Contains(out, "Tokens launched: 1"), "render counts tokens")
	uassert.True(t, strings.Contains(out, "XAN"), "render lists the symbol")
	uassert.True(t, !strings.Contains(out, "Xanpad Coin"), "render must not show user-supplied text")

	// Height parses in GetRequest.
	h, err := strconv.Atoi(strings.Split(GetRequest("XAN"), "|")[4])
	uassert.Equal(t, nil, err)
	uassert.True(t, h >= 0, "request height must be non-negative")
}
