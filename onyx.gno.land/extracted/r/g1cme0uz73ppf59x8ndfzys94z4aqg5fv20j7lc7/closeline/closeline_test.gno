package closeline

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

	// A weekly-style market: deadline in 2 hours, 15-minute window, opened at 40%.
	deadline := t0 + 7200
	level := int64(9_000_000_000_000) // 90,000
	testing.SetOriginCaller(Admin)
	id := OpenAbove(cross(cur), "BTC", level, deadline, 900, 4000, 60*One, "test", "in 2h", 5000, "test")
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
	gotYes := Buy(cross(cur), id, "yes", 20*One, 0)
	at(t0 + 600)
	testing.SetOriginCaller(bob)
	gotNo := Buy(cross(cur), id, "no", 15*One, 0)
	at(t0 + 1200)
	testing.SetOriginCaller(alice)
	back := Sell(cross(cur), id, "yes", gotYes/4, 0)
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
	if revive(func() { Buy(cross(cur), id, "no", One, 0) }) == nil {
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

	deadline := t0 + 3600
	testing.SetOriginCaller(Admin)
	a := OpenAbove(cross(cur), "SOL", 14_000_000_000, deadline, 900, 5000, 30*One, "gap", "in 1h", 7000, "test")
	testing.SetOriginCaller(Admin)
	b := OpenAbove(cross(cur), "SOL", 15_000_000_000, deadline, 900, 3000, 30*One, "gap", "in 1h", 7000, "test")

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
	c := OpenAbove(cross(cur), "SOL", 14_000_000_000, d2, 900, 5000, 30*One, "void", "later", 7000, "test")
	testing.SetOriginCaller(alice)
	got := Buy(cross(cur), c, "yes", 10*One, 0)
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
	deadline := t0 + 86400
	testing.SetOriginCaller(Admin)
	a := OpenAbove(cross(cur), "XAU", 400_000_000_000, deadline, 900, 2000, 60*One, "p", "1d", 1800, "test")
	testing.SetOriginCaller(Admin)
	b := OpenAbove(cross(cur), "XAU", 380_000_000_000, deadline, 900, 800, 60*One, "p", "1d", 1800, "test")
	testing.SetOriginCaller(alice)
	if BalanceOf(alice) < FaucetBelow {
		Faucet(cross(cur))
	}
	before := BalanceOf(alice)
	testing.SetOriginCaller(alice)
	out := BuyBundle(cross(cur), strconv.FormatUint(a, 10)+":below:3000000:0,"+strconv.FormatUint(b, 10)+":no:2000000:0", "protect")
	if len(strings.Split(out, ",")) != 2 || before-BalanceOf(alice) != 5*One {
		t.Errorf("bundle %s cost %d", out, before-BalanceOf(alice))
	}
	checkSolvent(t, getMarket(a))
	checkSolvent(t, getMarket(b))
	// A bundle with one bad leg buys nothing.
	before = BalanceOf(alice)
	testing.SetOriginCaller(alice)
	if revive(func() { BuyBundle(cross(cur), strconv.FormatUint(a, 10)+":no:1000000:0,999:no:1000000:0", "protect") }) == nil {
		t.Errorf("a bundle with a missing market went through")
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
