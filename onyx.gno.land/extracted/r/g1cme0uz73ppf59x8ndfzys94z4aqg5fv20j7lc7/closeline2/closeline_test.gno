package closeline2

import (
	"math"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"

	"gno.land/r/g1cme0uz73ppf59x8ndfzys94z4aqg5fv20j7lc7/feed"
)

var (
	reporter = testutils.TestAddress("reporter")
	alice    = testutils.TestAddress("alice")
	bob      = testutils.TestAddress("bob")
)

const t0 = int64(1_800_000_000)

// Prices signed by a fixed test key (shared/test vectors made with Node's ed25519), keyed
// "ASSET@secondsAfterT0@priceE8". The message is QuoteMessage on chain "dev".
type quote struct {
	p, t int64
	s    string
}

const testSigner = "f856c73295d899634a6974dd355dfba6e54da210ba82173f2703c094028a5c31"

var quotes = map[string]quote{
	"BTC@0@8990000000000": {8990000000000, 1800000000, "9acd2ad499afd73ef25630a24680cb33c9ac2c40665396154116af89eec4b904a51a0e664d0e853d60ce600e1752650415a4426a8638f31b1a5ecbff68b2d80b"},
	"BTC@600@8990000000000": {8990000000000, 1800000600, "86340616a1474af1d93a9e6b35826d4fe8b8919bbf551ba7fc86f35c00292eb6aeb11375f537d62681028e4c170c8db3dbd41487c3a0ac6a5c6828c5c805c40f"},
	"BTC@1200@8990000000000": {8990000000000, 1800001200, "d994e76a8d499ba62ce3c562cb2c52f7b1940ec002bc96b705fb506178eb8ffc60c3b0cdd3272998de99e70a2b6969f3edf27a224c39dc29c902efa0de043905"},
	"BTC@6300@8990000000000": {8990000000000, 1800006300, "ede1e68e4fb6f177a2800ebd99caad53746858e1d7669c3bf843771dce7d2609aa2986c887413eb8931807f0c039204fad7fa8673e22d4a5c7fc74f0cea6c80d"},
	"SOL@4800@14000000000": {14000000000, 1800004800, "f4a19484f058390c5f4e94578a40cbf0be781e3f88337022921950f978462d8cc1c800aeaf23eae53528b0141426ace67f828908d2a5041e7d4c05167e3a4c02"},
	"XAU@0@400000000000": {400000000000, 1800000000, "672590876c96822a906afa3e5161257318b34e29422b1639e90adaf242a049678a48aa48c0e228ce1552634d8fdce6f3ff7f9cfbef4dfc6faf13eb8a3debcf0f"},
	"BTC@0@9040000000000": {9040000000000, 1800000000, "ed9dd0cbaf1054d07c3600e3da0a4ab81259861991a928d91d79a9095434ebff2ff75d94a26463cea9b51e0c6ecf69061bd58b19e4a5e9991a70b780b9caeb0f"},
	"BTC@-91@8990000000000": {8990000000000, 1799999909, "89a9bab6c3d348043f8d26eb562658994d286634a70b1c948815d8ccf13543c0f5c23ec1bcabd9254e266694e575c06cd3258e07aafd4f743e09dd5b927d3c03"},
	"BTC@11@8990000000000": {8990000000000, 1800000011, "30cf3196afd15f84f5c1813afa9640d74b5d51502638f408a8d770e917e0bb3ccb90f3cb86c1daf9f6462622ee0dee2f3f2c42c2399351385e17ea8eee043703"},
}

func tq(key string) quote {
	v, ok := quotes[key]
	if !ok {
		panic("no test quote " + key)
	}
	return v
}

// at moves the chain clock. testing.SetOriginCaller must be called in the test body:
// it only affects the frame it runs in, and the harness resets it after each crossing call.
func at(t int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(t, 0)
	testing.SetContext(ctx)
}

func entry(id string, priceE8, pub int64) string {
	return id + "|" + strconv.FormatInt(priceE8, 10) + "|0|" + strconv.FormatInt(pub, 10) + "|3"
}

// invariant: every ticket is backed, and the realm holds every dollar it owes.
func checkSolvent(t *testing.T, m *Market) {
	t.Helper()
	yes, no := m.X, m.Y
	m.positions.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Position)
		yes += p.Yes
		no += p.No
		return false
	})
	if yes != m.Sets || no != m.Sets {
		t.Errorf("market %d: %d YES and %d NO exist for %d sets", m.ID, yes, no, m.Sets)
	}
}

func realmOwes() int64 {
	var owed int64
	openList.Iterate("", "", func(k string, _ any) bool {
		m := markets.Get(k).(*Market)
		owed += m.Sets + m.Fees
		return false
	})
	return owed
}

func TestTradeSettleAndPay(cur realm, t *testing.T) {
	at(t0)
	testing.SetOriginCaller(feed.Admin)
	feed.AddAsset(cross(cur), "BTC", "Bitcoin", 2000)
	testing.SetOriginCaller(feed.Admin)
	feed.SetReporter(cross(cur), reporter, true)
	testing.SetOriginCaller(Admin)
	MintHouse(cross(cur), Admin, 1_000*One)
	testing.SetOriginCaller(Admin)
	SetPriceSigner(cross(cur), testSigner, true)

	// A weekly-style market: deadline in 2 hours, 15-minute window, opened at 40%.
	deadline := t0 + 7200
	level := int64(9_000_000_000_000) // 90,000
	testing.SetOriginCaller(Admin)
	id := OpenAbove(cross(cur), "BTC", level, deadline, 900, 4000, 60*One, "test", "in 2h", 0, "")
	m := getMarket(id)
	if c := m.Chance(); math.Abs(c-0.4) > 1e-6 {
		t.Fatalf("opened at %v, want 0.4", c)
	}
	checkSolvent(t, m)

	// Alice and Bob get test dollars and trade.
	testing.SetOriginCaller(alice)
	Faucet(cross(cur))
	testing.SetOriginCaller(bob)
	Faucet(cross(cur))
	testing.SetOriginCaller(alice)
	k := tq("BTC@0@8990000000000")
	gotYes := Buy(cross(cur), id, "yes", 20*One, 0, k.p, k.t, k.s)
	at(t0 + 600)
	testing.SetOriginCaller(bob)
	k = tq("BTC@600@8990000000000")
	gotNo := Buy(cross(cur), id, "no", 15*One, 0, k.p, k.t, k.s)
	at(t0 + 1200)
	testing.SetOriginCaller(alice)
	k = tq("BTC@1200@8990000000000")
	back := Sell(cross(cur), id, "yes", gotYes/4, 0, k.p, k.t, k.s)
	if gotYes <= 20*One || gotNo <= 15*One || back <= 0 {
		t.Fatalf("trades: %d YES, %d NO, sold back for %d", gotYes, gotNo, back)
	}
	checkSolvent(t, m)
	if got := BalanceOf(selfAddress); got != realmOwes() {
		t.Errorf("realm holds %d, owes %d", got, realmOwes())
	}

	// No trading once the window opens; no settling before it closes.
	at(deadline - 900)
	testing.SetOriginCaller(bob)
	k = tq("BTC@6300@8990000000000")
	if revive(func() { Buy(cross(cur), id, "no", One, 0, k.p, k.t, k.s) }) == nil {
		t.Errorf("traded inside the settlement window")
	}
	testing.SetOriginCaller(bob)
	if revive(func() { Settle(cross(cur), id) }) == nil {
		t.Errorf("settled before the window closed")
	}

	// The reporter posts a price every 20 s through the window, averaging 90,100.
	for ts := deadline - 900; ts <= deadline; ts += 20 {
		at(ts + 2)
		testing.SetOriginCaller(reporter)
		feed.Post(cross(cur), entry("BTC", 9_010_000_000_000+((ts/20)%3-1)*100_000_000, ts))
	}
	aliceBefore, bobBefore := BalanceOf(alice), BalanceOf(bob)
	at(deadline + SettleDelaySecs)
	testing.SetOriginCaller(bob)
	rid := Settle(cross(cur), id)
	r := getReceipt(rid)
	if m.Status != StatusSettled || m.Result != "YES" || r.How != "scheduled" {
		t.Fatalf("status %s result %s how %s (%s)", m.Status, m.Result, r.How, r.Detail)
	}
	if len(r.Prices) != 46 || r.AverageE8 < level {
		t.Errorf("receipt: %d prices, average %d", len(r.Prices), r.AverageE8)
	}
	if BalanceOf(alice)-aliceBefore != gotYes-gotYes/4 {
		t.Errorf("alice was paid %d, holds %d YES", BalanceOf(alice)-aliceBefore, gotYes-gotYes/4)
	}
	if BalanceOf(bob) != bobBefore {
		t.Errorf("bob's NO tickets should pay nothing")
	}
	if BalanceOf(selfAddress) != realmOwes() {
		t.Errorf("after settlement the realm holds %d, owes %d", BalanceOf(selfAddress), realmOwes())
	}
	if !strings.Contains(r.Text(), "m 1 YES") || len(r.Hash) != 64 {
		t.Errorf("receipt text or hash: %s %s", r.Text(), r.Hash)
	}
	// Bob lost, Alice won: the leaderboard has Alice first.
	lb := leaderboard(10)
	if len(lb) != 2 || lb[0].Addr != alice || lb[1].Realized >= 0 {
		t.Errorf("leaderboard: %d players", len(lb))
	}
}

func TestGapMovesToNextWindowThenVoid(cur realm, t *testing.T) {
	at(t0)
	testing.SetOriginCaller(feed.Admin)
	feed.AddAsset(cross(cur), "SOL", "Solana", 2000)
	testing.SetOriginCaller(feed.Admin)
	feed.SetReporter(cross(cur), reporter, true)
	testing.SetOriginCaller(Admin)
	MintHouse(cross(cur), Admin, 1_000*One)
	testing.SetOriginCaller(Admin)
	SetPriceSigner(cross(cur), testSigner, true)

	deadline := t0 + 3600
	testing.SetOriginCaller(Admin)
	a := OpenAbove(cross(cur), "SOL", 14_000_000_000, deadline, 900, 5000, 30*One, "gap", "in 1h", 0, "")
	testing.SetOriginCaller(Admin)
	b := OpenAbove(cross(cur), "SOL", 15_000_000_000, deadline, 900, 3000, 30*One, "gap", "in 1h", 0, "")

	// Prices stop halfway through the scheduled window...
	for ts := deadline - 900; ts <= deadline-450; ts += 20 {
		at(ts + 1)
		testing.SetOriginCaller(reporter)
		feed.Post(cross(cur), entry("SOL", 14_500_000_000, ts))
	}
	// ...and come back for the next window, at 13.9 (below level a).
	for ts := deadline + 10; ts <= deadline+900; ts += 20 {
		at(ts + 1)
		testing.SetOriginCaller(reporter)
		feed.Post(cross(cur), entry("SOL", 13_900_000_000, ts))
	}
	at(deadline + SettleDelaySecs)
	testing.SetOriginCaller(alice)
	if revive(func() { Settle(cross(cur), a) }) == nil {
		t.Errorf("settled while the next window was still open")
	}
	at(deadline + 900 + SettleDelaySecs)
	testing.SetOriginCaller(alice)
	rid := Settle(cross(cur), a)
	r := getReceipt(rid)
	if r.How != "next window 1" || getMarket(a).Result != "NO" || getMarket(b).Result != "NO" {
		t.Errorf("how %s, results %s %s: %s", r.How, getMarket(a).Result, getMarket(b).Result, r.Detail)
	}

	// A market whose feed never comes back pays 50¢ a ticket once four extra windows fail.
	d2 := deadline + 7200
	at(deadline + 1200)
	testing.SetOriginCaller(Admin)
	c := OpenAbove(cross(cur), "SOL", 14_000_000_000, d2, 900, 5000, 30*One, "void", "later", 0, "")
	testing.SetOriginCaller(alice)
	k := tq("SOL@4800@14000000000")
	got := Buy(cross(cur), c, "yes", 10*One, 0, k.p, k.t, k.s)
	before := BalanceOf(alice)
	at(d2 + 4*900 + SettleDelaySecs)
	testing.SetOriginCaller(alice)
	Settle(cross(cur), c)
	if getMarket(c).Result != "VOID" || BalanceOf(alice)-before != got/2 {
		t.Errorf("void: result %s, alice got %d for %d tickets", getMarket(c).Result, BalanceOf(alice)-before, got)
	}
}

func TestVolatilityMarket(cur realm, t *testing.T) {
	at(t0)
	testing.SetOriginCaller(feed.Admin)
	feed.AddAsset(cross(cur), "JUP", "Jupiter", 5000)
	testing.SetOriginCaller(feed.Admin)
	feed.SetReporter(cross(cur), reporter, true)
	testing.SetOriginCaller(Admin)
	MintHouse(cross(cur), Admin, 1_000*One)
	testing.SetOriginCaller(Admin)
	SetPriceSigner(cross(cur), testSigner, true)

	// 8 hourly boundaries; the price alternates ±1% every hour.
	start := t0 + 3600
	deadline := start + 8*3600
	testing.SetOriginCaller(Admin)
	lo := OpenVol(cross(cur), "JUP", 4000, start, deadline, 3600, 300, 5000, 30*One, "vol", "8h", 9500, "test")
	testing.SetOriginCaller(Admin)
	hi := OpenVol(cross(cur), "JUP", 20000, start, deadline, 3600, 300, 3000, 30*One, "vol", "8h", 9500, "test")
	for i := int64(0); i <= 8; i++ {
		price := int64(100_000_000)
		if i%2 == 1 {
			price = 101_000_000
		}
		for k := int64(0); k < 3; k++ {
			ts := start + i*3600 - 200 + k*60
			at(ts + 1)
			testing.SetOriginCaller(reporter)
			feed.Post(cross(cur), entry("JUP", price, ts))
		}
	}
	at(deadline + SettleDelaySecs)
	testing.SetOriginCaller(bob)
	rid := Settle(cross(cur), lo)
	r := getReceipt(rid)
	// ln(1.01) ≈ 0.00995 every hour: realized vol = 0.00995 × √(8766) ≈ 93%.
	if r.RealizedBps < 9200 || r.RealizedBps > 9400 {
		t.Errorf("realized %d bps (%s)", r.RealizedBps, r.Detail)
	}
	if getMarket(lo).Result != "YES" || getMarket(hi).Result != "NO" {
		t.Errorf("results %s %s", getMarket(lo).Result, getMarket(hi).Result)
	}
}

func TestProtectBundle(cur realm, t *testing.T) {
	at(t0)
	testing.SetOriginCaller(feed.Admin)
	feed.AddAsset(cross(cur), "XAU", "Gold", 2000)
	testing.SetOriginCaller(Admin)
	MintHouse(cross(cur), Admin, 1_000*One)
	testing.SetOriginCaller(Admin)
	SetPriceSigner(cross(cur), testSigner, true)
	deadline := t0 + 86400
	testing.SetOriginCaller(Admin)
	a := OpenAbove(cross(cur), "XAU", 400_000_000_000, deadline, 900, 2000, 60*One, "p", "1d", 0, "")
	testing.SetOriginCaller(Admin)
	b := OpenAbove(cross(cur), "XAU", 380_000_000_000, deadline, 900, 800, 60*One, "p", "1d", 0, "")
	testing.SetOriginCaller(alice)
	if BalanceOf(alice) < FaucetBelow {
		Faucet(cross(cur))
	}
	before := BalanceOf(alice)
	testing.SetOriginCaller(alice)
	k := tq("XAU@0@400000000000")
	out := BuyBundle(cross(cur), strconv.FormatUint(a, 10)+":below:3000000:0,"+strconv.FormatUint(b, 10)+":no:2000000:0", "protect", k.p, k.t, k.s)
	if len(strings.Split(out, ",")) != 2 || before-BalanceOf(alice) != 5*One {
		t.Errorf("bundle %s cost %d", out, before-BalanceOf(alice))
	}
	checkSolvent(t, getMarket(a))
	checkSolvent(t, getMarket(b))
	// A bundle with one bad leg buys nothing.
	before = BalanceOf(alice)
	testing.SetOriginCaller(alice)
	if revive(func() { BuyBundle(cross(cur), strconv.FormatUint(a, 10)+":no:1000000:0,999:no:1000000:0", "protect", k.p, k.t, k.s) }) == nil {
		t.Errorf("a bundle with a missing market went through")
	}
}

func TestSignedPricesAndStalePoolLock(cur realm, t *testing.T) {
	at(t0)
	testing.SetOriginCaller(feed.Admin)
	feed.AddAsset(cross(cur), "BTC", "Bitcoin", 2000)
	testing.SetOriginCaller(Admin)
	MintHouse(cross(cur), Admin, 1_000*One)
	testing.SetOriginCaller(Admin)
	SetPriceSigner(cross(cur), testSigner, true)
	// BTC ≥ 90,000 in 2 hours, opened at 40% with 50% volatility: the band is checked.
	testing.SetOriginCaller(Admin)
	id := OpenAbove(cross(cur), "BTC", 9_000_000_000_000, t0+7200, 900, 4000, 60*One, "lock", "in 2h", 5000, "test")
	testing.SetOriginCaller(alice)
	if BalanceOf(alice) < FaucetBelow {
		Faucet(cross(cur))
	}

	// No price, a stale price, a price from the future or a forged signature: refused.
	near := tq("BTC@0@8990000000000") // fair ≈ 44%, within 5 points of the pool's 40%
	stale := tq("BTC@-91@8990000000000")
	future := tq("BTC@11@8990000000000")
	for name, fn := range map[string]func(){
		"no price":     func() { Buy(cross(cur), id, "yes", One, 0, 0, 0, "") },
		"stale price":  func() { Buy(cross(cur), id, "yes", One, 0, stale.p, stale.t, stale.s) },
		"future price": func() { Buy(cross(cur), id, "yes", One, 0, future.p, future.t, future.s) },
		"forged price": func() { Buy(cross(cur), id, "yes", One, 0, near.p+1, near.t, near.s) },
	} {
		testing.SetOriginCaller(alice)
		if revive(fn) == nil {
			t.Errorf("%s: the order went through", name)
		}
	}

	// BTC jumps to 90,400 (fair ≈ 72%) while the pool still says 40%: buying the cheap YES is
	// refused, buying NO (above fair) still fills.
	jump := tq("BTC@0@9040000000000")
	if f := FairChance(id, jump.p); f < 0.65 {
		t.Fatalf("fair chance %v", f)
	}
	testing.SetOriginCaller(alice)
	if revive(func() { Buy(cross(cur), id, "yes", 5*One, 0, jump.p, jump.t, jump.s) }) == nil {
		t.Errorf("bought cheap YES from a stale pool")
	}
	testing.SetOriginCaller(alice)
	if Buy(cross(cur), id, "no", One, 0, jump.p, jump.t, jump.s) <= 0 {
		t.Errorf("a NO order above fair should fill")
	}
	// The house (keeper) re-prices the pool without a lock, in steps, until it is in line.
	fair := FairChance(id, jump.p)
	for i := 0; i < 30 && getMarket(id).Chance() < fair-0.03; i++ {
		testing.SetOriginCaller(Admin)
		Buy(cross(cur), id, "yes", 5*One, 0, 0, 0, "")
	}
	if c := getMarket(id).Chance(); c < fair-0.05 {
		t.Fatalf("pool %v still far from fair %v", c, fair)
	}
	// Back in line: both sides trade at the fresh price.
	testing.SetOriginCaller(alice)
	if revive(func() { Buy(cross(cur), id, "yes", One, 0, jump.p, jump.t, jump.s) }) != nil {
		t.Errorf("YES should be open once the pool is back near fair (pool %v)", getMarket(id).Chance())
	}
	testing.SetOriginCaller(alice)
	if revive(func() { Buy(cross(cur), id, "no", One, 0, jump.p, jump.t, jump.s) }) != nil {
		t.Errorf("NO should be open at an in-line price")
	}
}

func TestRender(t *testing.T) {
	for _, p := range []string{"", "how", "leaderboard", "m/1", "r/1", "m/999"} {
		if Render(p) == "" {
			t.Errorf("empty page %q", p)
		}
	}
	if !strings.HasPrefix(MarketsJSON("all", 0), "[") || !strings.HasPrefix(StatsJSON(), "{") {
		t.Errorf("bad JSON")
	}
}
