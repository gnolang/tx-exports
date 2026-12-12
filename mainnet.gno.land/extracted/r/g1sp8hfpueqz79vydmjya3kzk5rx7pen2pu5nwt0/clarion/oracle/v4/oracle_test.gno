package oracle

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/nt/urequire/v0"
)

var (
	a1 = address("g1att1000000000000000000000000000000001")
	a2 = address("g1att2000000000000000000000000000000002")
	a3 = address("g1att3000000000000000000000000000000003")
	a4 = address("g1att4000000000000000000000000000000004")
	rp = address("g1reporter0000000000000000000000000000r")
)

const usd = 100_000_000 // 1.0 in fixed point

func bal(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }

func stake(cur realm, realmAddr, who address, amount int64) {
	syncBalance(realmAddr)
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", amount)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", amount)})
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(who))
	Stake(cross(cur))
}

func submit(cur realm, who address, sym string, price int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	Submit(cross(cur), sym, price)
}

func TestWeightedMedianIgnoresHeadCount(t *testing.T) {
	// One whale at 100 with 30 stake vs three wallets at 200 with 10 each:
	// equal weight, lower median is 100. Splitting buys nothing.
	pts := []point{{"w", 100, 30, 0}, {"s1", 200, 10, 0}, {"s2", 200, 10, 0}, {"s3", 200, 10, 0}}
	if m, _ := weightedMedian(pts); m != 100 {
		t.Fatalf("got %d", m)
	}
	pts = append(pts, point{"s4", 200, 1, 0})
	if m, _ := weightedMedian(pts); m != 200 {
		t.Fatalf("majority stake should win, got %d", m)
	}
}

func TestMathIsOverflowSafe(t *testing.T) {
	big := maxPrice
	if !withinBps(big, big-1, 1) {
		t.Fatal("near-equal huge prices are within 1bp")
	}
	if withinBps(big, big/2, 1000) {
		t.Fatal("half is not within 10%")
	}
	if m, _ := weightedMedian([]point{{"a", big, maxStake, 0}, {"b", big - 1, maxStake, 0}}); m != big-1 {
		t.Fatal("median at the int64 edge must not wrap")
	}
}

func TestQuorumAndFreshness(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	p := current()
	stake(cur, realmAddr, a1, p.MinStake)
	stake(cur, realmAddr, a2, p.MinStake)
	stake(cur, realmAddr, a3, p.MinStake)

	submit(cur, a1, "Q/USD", 2*usd)
	submit(cur, a2, "Q/USD", 2*usd)
	if _, _, ok := GetPrice("Q/USD"); ok {
		t.Fatal("two attesters are below quorum: no price")
	}
	submit(cur, a3, "Q/USD", 3*usd)
	price, n, ok := GetPrice("Q/USD")
	if !ok || n != 3 || price != 2*usd {
		t.Fatalf("expected 2.0 from 3 attesters, got %d n=%d ok=%v", price, n, ok)
	}
	at := chainHeight()
	testing.SkipHeights(p.FreshBlocks + 1)
	if _, _, ok := GetPrice("Q/USD"); ok {
		t.Fatal("stale samples must not produce a price")
	}
	if got, _, ok := GetPriceAt("Q/USD", at); !ok || got != 2*usd {
		t.Fatal("GetPriceAt must still answer for the historical height")
	}
}

// The v2 bug: a >5% move froze the feed forever. Here a 50% move goes
// through as soon as most stake reports it.
func TestBigMarketMoveIsNotStuck(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	ensureStaked(cur, realmAddr)
	for _, a := range []address{a1, a2, a3} {
		submit(cur, a, "M/USD", 10*usd)
	}
	submit(cur, a1, "M/USD", 15*usd)
	submit(cur, a2, "M/USD", 15*usd)
	if price, _, _ := GetPrice("M/USD"); price != 15*usd {
		t.Fatalf("a 50%% move should be accepted once a majority agrees, got %d", price)
	}
}

func TestLiarIsSlashedAndReporterPaid(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	ensureStaked(cur, realmAddr)
	stake(cur, realmAddr, a4, current().MinStake)
	for _, a := range []address{a1, a2, a3} {
		submit(cur, a, "L/USD", 5*usd)
	}
	submit(cur, a4, "L/USD", 9*usd) // lie: 80% off
	f := feeds.Get("L/USD").(*feedState)
	lieSeq := f.latest[a4.String()]
	if price, _, _ := GetPrice("L/USD"); price != 5*usd {
		t.Fatal("one liar cannot move the weighted median")
	}

	testing.SetRealm(testing.NewUserRealm(rp))
	urequire.AbortsContains(t, cur, "peers can still report", func() {
		Slash(cross(cur), "L/USD", lieSeq)
	})

	testing.SkipHeights(current().FreshBlocks + 1)
	syncBalance(realmAddr)
	ok, reason, _, _ := CheckSlashable("L/USD", lieSeq)
	if !ok {
		t.Fatalf("lie should be slashable: %s", reason)
	}
	r0 := bal(rp)
	before, _, _, _, _ := GetAttester(a4.String())
	testing.SetRealm(testing.NewUserRealm(rp))
	Slash(cross(cur), "L/USD", lieSeq)
	after, _, slashed, _, _ := GetAttester(a4.String())
	want := before / 10000 * current().SlashBps
	bounty := want / 10000 * ReporterShareBps
	if slashed != want || before-after != want {
		t.Fatal("liar must lose SlashBps of stake")
	}
	if bal(rp)-r0 != bounty {
		t.Fatalf("reporter gets %d bps of the slash: want %d, got %d", ReporterShareBps, bounty, bal(rp)-r0)
	}

	// honest samples cannot be slashed
	honestSeq := f.latest[a1.String()]
	testing.SetRealm(testing.NewUserRealm(rp))
	urequire.AbortsContains(t, cur, "within the band", func() {
		Slash(cross(cur), "L/USD", honestSeq)
	})
	testing.SetRealm(testing.NewUserRealm(rp))
	urequire.AbortsContains(t, cur, "already slashed", func() {
		Slash(cross(cur), "L/USD", lieSeq)
	})
}

// The v3 hole, found in review: a liar reports its own bad sample from a
// second wallet. In v3 the reporter kept the whole slash, so the liar lost
// nothing. In v4 the liar's two wallets together still lose 90% of it.
func TestSelfSlashStillCostsTheLiar(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	ensureStaked(cur, realmAddr)
	liar := address("g1liar00000000000000000000000000000000l")
	liar2 := address("g1liar20000000000000000000000000000000m") // same person
	stake(cur, realmAddr, liar, current().MinStake)
	for _, a := range []address{a1, a2, a3} {
		submit(cur, a, "X/USD", 3*usd)
	}
	submit(cur, liar, "X/USD", 6*usd)
	f := feeds.Get("X/USD").(*feedState)
	lieSeq := f.latest[liar.String()]

	testing.SkipHeights(current().FreshBlocks + 1)
	syncBalance(realmAddr)
	stake0, _, _, _, _ := GetAttester(liar.String())
	w0 := bal(liar2)
	burned0 := Burned()
	testing.SetRealm(testing.NewUserRealm(liar2))
	Slash(cross(cur), "X/USD", lieSeq)

	stake1, _, _, _, _ := GetAttester(liar.String())
	penalty := stake0 - stake1
	recovered := bal(liar2) - w0
	netLoss := penalty - recovered
	if netLoss != penalty-penalty/10000*ReporterShareBps {
		t.Fatalf("self-reporting must still lose 90%% of the penalty: penalty %d, recovered %d", penalty, recovered)
	}
	if Burned()-burned0 != netLoss {
		t.Fatal("the unpaid part of the slash must be burned")
	}
	if escrowed < burned {
		t.Fatal("burned coins must stay in escrow")
	}
}

// The v3 gap, found in review: a snapshot built from samples that were
// already old must not be returned for a height where they are stale.
func TestGetPriceAtRejectsStaleSamplesBehindASnapshot(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	ensureStaked(cur, realmAddr)
	fresh := current().FreshBlocks
	submit(cur, a1, "Z/USD", 2*usd)
	submit(cur, a2, "Z/USD", 2*usd)
	start := chainHeight()
	// The third sample arrives late, so the snapshot it triggers is built
	// partly from samples that are already fresh-1 blocks old.
	testing.SkipHeights(fresh - 1)
	submit(cur, a3, "Z/USD", 2*usd)
	published := chainHeight()
	if _, _, ok := GetPriceAt("Z/USD", published); !ok {
		t.Fatal("the snapshot is good at the block it was published")
	}
	// Two blocks later the snapshot itself is young, but a1's and a2's
	// samples are older than the freshness window. GetPrice says no quorum,
	// and GetPriceAt must agree.
	at := published + 2
	testing.SkipHeights(2)
	if _, _, ok := GetPrice("Z/USD"); ok {
		t.Fatal("GetPrice should have no fresh quorum here")
	}
	if _, _, ok := GetPriceAt("Z/USD", at); ok {
		t.Fatalf("GetPriceAt must not use samples from block %d at block %d", start, at)
	}
}

// An early mover in a real market move is not slashed, because peers who
// report the new level later in the window count.
func TestEarlyMoverIsNotSlashed(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	ensureStaked(cur, realmAddr)
	for _, a := range []address{a1, a2, a3} {
		submit(cur, a, "E/USD", 10*usd)
	}
	testing.SkipHeights(current().FreshBlocks + 1)
	submit(cur, a1, "E/USD", 20*usd) // first to see the move
	f := feeds.Get("E/USD").(*feedState)
	early := f.latest[a1.String()]
	testing.SkipHeights(3)
	submit(cur, a2, "E/USD", 20*usd)
	submit(cur, a3, "E/USD", 20*usd)
	testing.SkipHeights(current().FreshBlocks + 1)
	if ok, reason, _, _ := CheckSlashable("E/USD", early); ok {
		t.Fatalf("an honest early mover must not be slashable (%s)", reason)
	}
}

func TestStakeRulesAndUnbonding(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	small := address("g1small0000000000000000000000000000000s")
	stake(cur, realmAddr, small, current().MinStake-1)
	testing.SetRealm(testing.NewUserRealm(small))
	urequire.AbortsContains(t, cur, "below minimum", func() {
		Submit(cross(cur), "S/USD", usd)
	})
	nobody := address("g1nobody000000000000000000000000000000n")
	testing.SetRealm(testing.NewUserRealm(nobody))
	urequire.AbortsContains(t, cur, "not a staked attester", func() {
		Submit(cross(cur), "S/USD", usd)
	})

	testing.SetRealm(testing.NewUserRealm(small))
	Unbond(cross(cur))
	testing.SetRealm(testing.NewUserRealm(small))
	urequire.AbortsContains(t, cur, "still unbonding", func() {
		Withdraw(cross(cur))
	})
	testing.SkipHeights(current().UnbondBlocks)
	syncBalance(realmAddr)
	s0 := bal(small)
	testing.SetRealm(testing.NewUserRealm(small))
	Withdraw(cross(cur))
	if bal(small)-s0 != current().MinStake-1 {
		t.Fatal("withdraw should return the full remaining stake")
	}
}

func TestParamsAreTimelocked(cur realm, t *testing.T) {
	admin = a1
	testing.SetRealm(testing.NewUserRealm(a2))
	urequire.AbortsContains(t, cur, "admin only", func() {
		ProposeParams(cross(cur), 50, 3, 10_000_000, 1000, 5000, 200)
	})
	testing.SetRealm(testing.NewUserRealm(a1))
	urequire.AbortsContains(t, cur, "UnbondBlocks", func() {
		ProposeParams(cross(cur), 50, 3, 10_000_000, 1000, 5000, 50)
	})
	testing.SetRealm(testing.NewUserRealm(a1))
	ProposeParams(cross(cur), 60, 3, 10_000_000, 1000, 5000, 200)
	urequire.AbortsContains(t, cur, "timelock", func() {
		ExecuteParams(cross(cur))
	})
	testing.SkipHeights(TimelockBlocks)
	ExecuteParams(cross(cur))
	if current().FreshBlocks != 60 {
		t.Fatal("change should apply after the timelock")
	}
}

func TestRenderRecomputes(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	ensureStaked(cur, realmAddr)
	for _, a := range []address{a1, a2, a3} {
		submit(cur, a, "R/USD", 7*usd)
	}
	page := Render("R/USD")
	if !strings.Contains(page, "re-computed in the VM") || !strings.Contains(page, "7") {
		t.Fatalf("feed page should self-verify:\n%s", page)
	}
	if !strings.Contains(Render(""), "R/USD") {
		t.Fatal("index should list the feed")
	}
}

// ensureStaked makes sure a1..a3 hold at least MinStake.
func ensureStaked(cur realm, realmAddr address) {
	for _, a := range []address{a1, a2, a3} {
		s, _, _, _, _ := GetAttester(a.String())
		if s < current().MinStake {
			stake(cur, realmAddr, a, current().MinStake-s)
		}
	}
}

func chainHeight() int64 { return runtime.ChainHeight() }

// syncBalance tops the realm's mock balance up to what it has escrowed.
// The test harness does not carry coin balances across test functions the
// way it carries realm state, so without this a later test would see
// stake recorded in escrow that no longer exists in the mock bank.
func syncBalance(realmAddr address) {
	if d := escrowed - bal(realmAddr); d > 0 {
		testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", d)})
	}
}

// GetPriceAt must never see a price published after the asked height.
func TestGetPriceAtIgnoresLaterBlocks(cur realm, t *testing.T) {
	realmAddr := cur.Address()
	ensureStaked(cur, realmAddr)
	for _, a := range []address{a1, a2, a3} {
		submit(cur, a, "T/USD", 4*usd)
	}
	at := chainHeight()
	testing.SkipHeights(1)
	for _, a := range []address{a1, a2, a3} {
		submit(cur, a, "T/USD", 8*usd)
	}
	if p, pub, ok := GetPriceAt("T/USD", at); !ok || p != 4*usd || pub != at {
		t.Fatalf("price at %d should be 4.0, got %d (published %d)", at, p, pub)
	}
	if p, _, _ := GetPriceAt("T/USD", at+1); p != 8*usd {
		t.Fatal("next block should see the new price")
	}
}
