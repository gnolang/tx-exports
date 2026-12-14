package launchpad_v2

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	curve "gno.land/p/g1fkcy9pckkc4txlc85qe0w3zwzsmu0p4h8rtlf8/curve_v2"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)


func self() address { return chain.PackageAddress("gno.land/r/g1fkcy9pckkc4txlc85qe0w3zwzsmu0p4h8rtlf8/launchpad_v2") }

var baseline int64

func reset() {
	byID = avl.NewTree()
	bySymbol = avl.NewTree()
	graduated = avl.NewTree()
	idSeq, gradSeq = 0, 0
	protocolFees = 0
	baseline = realmBalance()
}

func realmBalance() int64 { return banker.NewReadonlyBanker().GetCoin(self(), "ugnot") }
func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

// send mimics a call with coins attached: the chain credits the realm and
// exposes the coins through OriginSend.
func send(n int64) {
	coins := chain.Coins{{Denom: "ugnot", Amount: n}}
	testing.IssueCoins(self(), coins)
	testing.SetOriginSend(coins)
}

// abandon forgets the coins of a call that was expected to abort.
func abandon(n int64) { baseline += n }

func checkSolvency(t *testing.T) {
	t.Helper()
	uassert.Equal(t, realmBalance()-baseline, Liabilities())
}

func TestLifecycle(cur realm, t *testing.T) {
	reset()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	admin := testutils.TestAddress("admin")
	treasury = admin

	// Launch with a 0.1 GNOT first buy on top of the 1 GNOT creation fee.
	testing.SetRealm(testing.NewUserRealm(alice))
	send(1_100_000)
	CreateToken(cross(cur), "Token LIFE", "LIFE", "a test token")
	uassert.Equal(t, 1, TokenCount())
	uassert.Equal(t, "CURVE", Phase("LIFE"))
	uassert.Equal(t, int64(1_000_000_000_000_000), TotalSupply("LIFE"))
	uassert.Equal(t, true, BalanceOf("LIFE", alice) > 0)
	uassert.Equal(t, uint64(1_000_000), protocolFees)
	checkSolvency(t)

	// A buy matches the pure curve math.
	ref, _ := curve.NewCurve(curve.DefaultParams())
	ref.Buy(99_000) // alice's first buy, 100,000 minus the 1,000 fee
	want, _ := ref.Buy(148_500)
	uassert.Equal(t, int64(want), QuoteBuy("LIFE", 150_000))
	testing.SetRealm(testing.NewUserRealm(bob))
	send(150_000)
	got := Buy(cross(cur), "LIFE", int64(want))
	uassert.Equal(t, int64(want), got)
	uassert.Equal(t, got, BalanceOf("LIFE", bob))
	checkSolvency(t)

	// Slippage aborts.
	testing.SetRealm(testing.NewUserRealm(bob))
	send(150_000)
	uassert.AbortsContains(t, cur, "slippage", func() { Buy(cross(cur), "LIFE", got*2) })
	abandon(150_000)

	// Direct sell, no approval needed.
	q := QuoteSell("LIFE", got)
	uassert.Equal(t, true, q > 0 && q < 150_000)
	before := balance(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	paid := Sell(cross(cur), "LIFE", got, q)
	uassert.Equal(t, q, paid)
	uassert.Equal(t, paid, balance(bob)-before)
	uassert.Equal(t, int64(0), BalanceOf("LIFE", bob))
	checkSolvency(t)

	// Only the creator claims the curve fees, only the treasury claims creation fees.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only the creator", func() { ClaimCreatorFees(cross(cur), "LIFE") })
	testing.SetRealm(testing.NewUserRealm(alice))
	before = balance(alice)
	fees := ClaimCreatorFees(cross(cur), "LIFE")
	uassert.Equal(t, true, fees > 0)
	uassert.Equal(t, fees, balance(alice)-before)
	uassert.AbortsContains(t, cur, "no fees to claim", func() { ClaimCreatorFees(cross(cur), "LIFE") })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "only the treasury", func() { ClaimProtocolFees(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.Equal(t, int64(1_000_000), ClaimProtocolFees(cross(cur)))
	checkSolvency(t)

	// Token wrappers.
	carol := testutils.TestAddress("carol")
	testing.SetRealm(testing.NewUserRealm(alice))
	Transfer(cross(cur), "LIFE", carol, 10)
	uassert.Equal(t, int64(10), BalanceOf("LIFE", carol))
	uassert.AbortsContains(t, cur, "launchpad itself", func() { Transfer(cross(cur), "LIFE", self(), 1) })
	Approve(cross(cur), "LIFE", bob, 5)
	testing.SetRealm(testing.NewUserRealm(bob))
	TransferFrom(cross(cur), "LIFE", alice, carol, 5)
	uassert.Equal(t, int64(15), BalanceOf("LIFE", carol))
	uassert.Equal(t, int64(0), Allowance("LIFE", alice, bob))
}

func TestValidation(cur realm, t *testing.T) {
	reset()
	alice := testutils.TestAddress("alice2")
	testing.SetRealm(testing.NewUserRealm(alice))

	try := func(msg string, name, symbol, desc string) {
		send(1_000_000)
		uassert.AbortsContains(t, cur, msg, func() { CreateToken(cross(cur), name, symbol, desc) })
		abandon(1_000_000)
	}
	try("2 to 10", "Ok", "A", "")
	try("capital letters", "Ok", "lower", "")
	try("reserved", "Ok", "GNOT", "")
	try("1 to 32", "", "VALIDA", "")
	try("letters, digits", "Ok[1]", "VALIDA", "")
	try("start or end with a space", " Ok", "VALIDA", "")
	try("printable ASCII", "Ok", "VALIDA", "<b>")
	try("280", "Ok", "VALIDA", strings.Repeat("x", 281))

	send(999_999)
	uassert.AbortsContains(t, cur, "attach at least 1 GNOT", func() { CreateToken(cross(cur), "Ok", "VALIDA", "") })
	abandon(999_999)

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000}, {Denom: "uatom", Amount: 1}})
	uassert.AbortsContains(t, cur, "exactly one coin", func() { CreateToken(cross(cur), "Ok", "VALIDA", "") })
	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: 5_000_000}})
	uassert.AbortsContains(t, cur, "only ugnot", func() { CreateToken(cross(cur), "Ok", "VALIDA", "") })

	// A realm caller is refused even with coins attached.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g1fkcy9pckkc4txlc85qe0w3zwzsmu0p4h8rtlf8/other"))
	send(1_000_000)
	uassert.AbortsContains(t, cur, "direct user call", func() { CreateToken(cross(cur), "Ok", "VALIDA", "") })
	abandon(1_000_000)
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.Equal(t, 0, TokenCount())

	// Duplicate symbol.
	testing.SetRealm(testing.NewUserRealm(alice))
	send(1_000_000)
	CreateToken(cross(cur), "Dupe", "DUPE", "")
	send(1_000_000)
	uassert.AbortsContains(t, cur, "already taken", func() { CreateToken(cross(cur), "Other", "DUPE", "") })
	abandon(1_000_000)
	checkSolvency(t)
}

func TestGraduation(cur realm, t *testing.T) {
	reset()
	alice := testutils.TestAddress("alice3")
	whale := testutils.TestAddress("whale")
	testing.SetRealm(testing.NewUserRealm(alice))
	send(1_000_000)
	CreateToken(cross(cur), "Token GRAD", "GRAD", "a test token")

	// 20 different buyers each stay under the 2% limit.
	for i := 0; i < 20; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("buyer" + strconv.Itoa(i))))
		send(150_000)
		Buy(cross(cur), "GRAD", 0)
	}
	uassert.Equal(t, "CURVE", Phase("GRAD"))

	// A big buy inside the early window is refused. Then the window ends with
	// time, which the test simulates by moving the launch time back.
	testing.SetRealm(testing.NewUserRealm(whale))
	send(100_000_000)
	uassert.AbortsContains(t, cur, "early buy limit", func() { Buy(cross(cur), "GRAD", 0) })
	abandon(100_000_000)
	mustToken("GRAD").createdAt -= earlyWindowSecs + 1

	// One big buy finishes the curve, takes only what is left and is refunded.
	before := balance(whale)
	testing.SetRealm(testing.NewUserRealm(whale))
	send(100_000_000)
	got := Buy(cross(cur), "GRAD", 0)
	uassert.Equal(t, true, got > 0)
	uassert.Equal(t, "GRADUATED", Phase("GRAD"))
	uassert.Equal(t, int64(10_000), ProgressBps("GRAD"))
	uassert.Equal(t, 1, graduated.Size())
	rec := mustToken("GRAD")
	uassert.Equal(t, params.TargetRaise(), rec.pool.Quote())
	uassert.Equal(t, params.ReservedTokens, rec.pool.Token())
	uassert.Equal(t, true, balance(whale)-before > 0) // the refund
	checkSolvency(t)

	// Pool trading, fee stays in the pool.
	trader := testutils.TestAddress("trader")
	q := QuoteBuy("GRAD", 1_000_000)
	uassert.Equal(t, true, q > 0)
	testing.SetRealm(testing.NewUserRealm(trader))
	send(1_000_000)
	bought := Buy(cross(cur), "GRAD", q)
	uassert.Equal(t, q, bought)
	sq := QuoteSell("GRAD", bought)
	testing.SetRealm(testing.NewUserRealm(trader))
	paid := Sell(cross(cur), "GRAD", bought, sq)
	uassert.Equal(t, sq, paid)
	uassert.Equal(t, true, paid < 1_000_000)
	checkSolvency(t)

	// The page shows the graduated token.
	out := Render("graduated")
	uassert.Equal(t, true, strings.Contains(out, "GRAD"))
	page := Render("token/GRAD")
	uassert.Equal(t, true, strings.Contains(page, "GRADUATED"))
}

func TestRenderEscapes(cur realm, t *testing.T) {
	reset()
	alice := testutils.TestAddress("alice4")
	testing.SetRealm(testing.NewUserRealm(alice))
	send(1_000_000)
	CreateToken(cross(cur), "Evil Token", "EVILX", "[click](http://evil.example) *bold* `code`")
	page := Render("token/EVILX")
	uassert.Equal(t, true, strings.Contains(page, "Evil Token (EVILX)"))
	uassert.Equal(t, false, strings.Contains(page, "[click](http"))
	uassert.Equal(t, true, strings.Contains(page, `\[click\]\(http://evil.example\)`))
	uassert.Equal(t, true, strings.Contains(Render("token/NOPE"), "Not found"))
	uassert.Equal(t, true, strings.Contains(Render(""), "Sproutpad"))
}

// Trading does not end the early window. Only time does, so one address cannot
// close it by trading with itself.
func TestEarlyWindowIsTimeBased(cur realm, t *testing.T) {
	reset()
	alice := testutils.TestAddress("alice4")
	mallory := testutils.TestAddress("mallory")
	testing.SetRealm(testing.NewUserRealm(alice))
	send(1_000_000)
	CreateToken(cross(cur), "Token WIN", "WIN", "a test token")

	// Mallory makes 12 minimum buys and sells everything back, 24 trades in all.
	for i := 0; i < 12; i++ {
		testing.SetRealm(testing.NewUserRealm(mallory))
		send(10_000)
		Buy(cross(cur), "WIN", 0)
	}
	held := BalanceOf("WIN", mallory)
	testing.SetRealm(testing.NewUserRealm(mallory))
	Sell(cross(cur), "WIN", held, 0)
	uassert.Equal(t, true, mustToken("WIN").trades >= 13)

	// The cap still applies to her.
	testing.SetRealm(testing.NewUserRealm(mallory))
	send(5_000_000)
	uassert.AbortsContains(t, cur, "early buy limit", func() { Buy(cross(cur), "WIN", 0) })
	abandon(5_000_000)
	uassert.Equal(t, true, earlyOpen(mustToken("WIN")))

	// Many more trades from other addresses still do not end it.
	for i := 0; i < 20; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("w" + strconv.Itoa(i))))
		send(10_000)
		Buy(cross(cur), "WIN", 0)
	}
	uassert.Equal(t, true, earlyOpen(mustToken("WIN")))
	testing.SetRealm(testing.NewUserRealm(mallory))
	send(5_000_000)
	uassert.AbortsContains(t, cur, "early buy limit", func() { Buy(cross(cur), "WIN", 0) })
	abandon(5_000_000)

	// After the window she can buy.
	mustToken("WIN").createdAt -= earlyWindowSecs + 1
	uassert.Equal(t, false, earlyOpen(mustToken("WIN")))
	testing.SetRealm(testing.NewUserRealm(mallory))
	send(5_000_000)
	got := Buy(cross(cur), "WIN", 0)
	uassert.Equal(t, true, got > 0)
	checkSolvency(t)
}
