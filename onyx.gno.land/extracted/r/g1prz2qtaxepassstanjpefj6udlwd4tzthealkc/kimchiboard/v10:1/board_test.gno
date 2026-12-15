package kimchiboard

import (
	"encoding/base64"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	rep1    = testutils.TestAddress("rep1")
	rep2    = testutils.TestAddress("rep2")
	rep3    = testutils.TestAddress("rep3")
	outside = testutils.TestAddress("outside")
)

// payload builds a report: BTC at upbit/bithumb won and usd dollars, the
// other coins at fixed prices, fx in whole won per dollar.
func payload(t int64, fx, upbit, bithumb, usd int64) string {
	return "t=" + strconv.FormatInt(t, 10) +
		";fx=" + strconv.FormatInt(fx*10_000, 10) +
		";usdt=" + strconv.FormatInt(fx*100+1_400, 10) + // USDT 14 won over the rate
		";BTC=" + strconv.FormatInt(upbit*100, 10) + "," + strconv.FormatInt(bithumb*100, 10) + "," + strconv.FormatInt(usd*1_000_000, 10) +
		";ETH=420000000,420100000,3000000000" +
		";XRP=300000,300100,2100000" +
		";SOL=20000000,20010000,140000000"
}

func setup(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin))
	AddReporter(cross(cur), rep1, "rep1", "coinbase + frankfurter")
	AddReporter(cross(cur), rep2, "rep2", "kraken + open.er-api")
	AddReporter(cross(cur), rep3, "rep3", "bitstamp + currency-api")
}

func submitAs(cur realm, who address, p string) int64 {
	testing.SetRealm(testing.NewUserRealm(who))
	return Submit(cross(cur), p)
}

func TestOnlyAdminManagesReporters(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(outside))
	uassert.AbortsWithMessage(t, cur, "only the admin can do this", func() {
		AddReporter(cross(cur), outside, "me", "")
	})
	uassert.AbortsWithMessage(t, cur, "only the admin can do this", func() {
		SetQuorum(cross(cur), 1)
	})
	uassert.AbortsWithMessage(t, cur, "only the admin can do this", func() {
		SetKeepRounds(cross(cur), 48)
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.AbortsContains(t, cur, "keep rounds must be between", func() { SetKeepRounds(cross(cur), 5) })
	SetKeepRounds(cross(cur), 48)
	uassert.Equal(t, 48, KeepRounds())
	SetKeepRounds(cross(cur), MaxKeepRounds)
}

func TestRoundLifecycle(cur realm, t *testing.T) {
	setup(cur, t)
	now := time.Now().Unix()

	// an outsider cannot report
	testing.SetRealm(testing.NewUserRealm(outside))
	uassert.AbortsWithMessage(t, cur, "caller is not an active reporter", func() {
		Submit(cross(cur), payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	})

	// first report: round exists but is not confirmed, nothing readable yet
	id := submitAs(cur, rep1, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	uassert.Equal(t, now/RoundSeconds, id)
	uassert.Equal(t, 1, ReportCount(id))
	_, ok := PremiumAt("BTC", "upbit", id)
	uassert.False(t, ok, "one report must not be readable")
	uassert.Equal(t, int64(0), LatestRound())

	// the same key cannot report twice in a round
	testing.SetRealm(testing.NewUserRealm(rep1))
	uassert.AbortsContains(t, cur, "already reported in round", func() {
		Submit(cross(cur), payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	})

	// second report confirms the round (quorum 2)
	submitAs(cur, rep2, payload(now, 1402, 142_900_000, 142_700_000, 100_050))
	uassert.Equal(t, id, LatestRound())
	ppm, ok := PremiumAt("BTC", "upbit", id)
	uassert.True(t, ok)
	// medians of two: fx 1401, upbit 142,850,000, usd 100,025 -> implied 140,135,025
	// premium = 142,850,000 / 140,135,025 - 1 = +1.93739%, rounded toward zero
	uassert.Equal(t, int64(19_373), ppm)

	// third report with a wild BTC price: the median of three ignores it
	submitAs(cur, rep3, payload(now, 1401, 160_000_000, 142_680_000, 100_025))
	ppm, _ = PremiumAt("BTC", "upbit", id)
	// medians of three: fx 1401, upbit 142,900,000, usd 100,025 -> +1.9730%
	uassert.Equal(t, int64(19_730), ppm)
	up, bt, usd, fx, ok := Prices("BTC", id)
	uassert.True(t, ok)
	uassert.Equal(t, int64(14_290_000_000), up)
	uassert.Equal(t, int64(14_268_000_000), bt)
	uassert.Equal(t, int64(100_025_000_000), usd)
	uassert.Equal(t, int64(14_010_000), fx)

	// the coin's own part prices the dollar at the USDT median (1,415 won):
	// 142,900,000 / (100,025 x 1,415) - 1 = +0.96416%
	own, ok := CoinPremiumAt("BTC", "upbit", id)
	uassert.True(t, ok)
	uassert.Equal(t, int64(9_641), own)
	_, ok = CoinPremiumAt("BTC", "binance", id)
	uassert.False(t, ok, "unknown venue")

	// USDT 14 won over a rate of 1401 is +0.9993%
	u, ok := USDTPremium(id)
	uassert.True(t, ok)
	uassert.Equal(t, int64(9_992), u)

	// the round page stars the wild value
	page := Render("round/" + strconv.FormatInt(id, 10))
	uassert.True(t, strings.Contains(page, "160,000,000 *"), "wild value must be starred")

	// next round: reports land in a new round id
	testing.SkipHeights(RoundSeconds / 5)
	now2 := time.Now().Unix()
	id2 := submitAs(cur, rep1, payload(now2, 1400, 140_000_000, 140_000_000, 100_000))
	uassert.Equal(t, id+1, id2)
	uassert.Equal(t, id, LatestRound(), "a one-report round must not become latest")
	p, round, updated, ok := Premium("BTC", "bithumb")
	uassert.True(t, ok)
	uassert.Equal(t, id, round)
	uassert.True(t, updated > 0)
	_ = p
}

func TestStaleAndBadPayloads(cur realm, t *testing.T) {
	setup(cur, t)
	now := time.Now().Unix()
	testing.SetRealm(testing.NewUserRealm(rep2))
	uassert.AbortsContains(t, cur, "away from block time", func() {
		Submit(cross(cur), payload(now-MaxSkewSeconds-1, 1400, 1, 1, 1))
	})
	uassert.AbortsContains(t, cur, "missing asset SOL", func() {
		Submit(cross(cur), "t="+strconv.FormatInt(now, 10)+";fx=1;usdt=1;BTC=1,1,1;ETH=1,1,1;XRP=1,1,1")
	})
	uassert.AbortsContains(t, cur, "prices must be positive", func() {
		Submit(cross(cur), "t="+strconv.FormatInt(now, 10)+";fx=1;usdt=1;BTC=1,-1,1;ETH=1,1,1;XRP=1,1,1;SOL=1,1,1")
	})
	uassert.AbortsContains(t, cur, "unknown asset DOGE", func() {
		Submit(cross(cur), "t="+strconv.FormatInt(now, 10)+";fx=1;usdt=1;DOGE=1,1,1")
	})
	uassert.AbortsContains(t, cur, "t, fx and usdt are required", func() {
		Submit(cross(cur), "BTC=1,1,1;ETH=1,1,1;XRP=1,1,1;SOL=1,1,1")
	})
}

func TestRemovedReporterCannotReport(cur realm, t *testing.T) {
	setup(cur, t)
	testing.SetRealm(testing.NewUserRealm(admin))
	RemoveReporter(cross(cur), rep3)
	testing.SkipHeights(RoundSeconds / 5)
	now := time.Now().Unix()
	testing.SetRealm(testing.NewUserRealm(rep3))
	uassert.AbortsWithMessage(t, cur, "caller is not an active reporter", func() {
		Submit(cross(cur), payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	})
	// re-adding waits in the queue for ChangeDelay, then applies
	testing.SetRealm(testing.NewUserRealm(admin))
	id := AddReporter(cross(cur), rep3, "rep3", "bitstamp + currency-api")
	uassert.True(t, id > 0, "re-adding after reports must be queued")
	uassert.True(t, strings.Contains(Render("reporters"), "add or update reporter rep3"), "the queue is public")
	testing.SetRealm(testing.NewUserRealm(rep3))
	uassert.AbortsWithMessage(t, cur, "caller is not an active reporter", func() {
		Submit(cross(cur), payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	})
	testing.SkipHeights(ChangeDelay/5 + 1)
	now = time.Now().Unix()
	uassert.NotAborts(t, cur, func() {
		submitAs(cur, rep3, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	})
}

func TestAdminLimits(cur realm, t *testing.T) {
	setup(cur, t)
	// lowering the quorum waits; raising it is immediate
	testing.SetRealm(testing.NewUserRealm(admin))
	SetQuorum(cross(cur), 3)
	uassert.Equal(t, 3, Quorum())
	id := SetQuorum(cross(cur), 1)
	uassert.True(t, id > 0)
	uassert.Equal(t, 3, Quorum(), "a lower quorum must wait")
	uassert.Equal(t, 0, ApplyChanges(cross(cur)), "not due yet")
	testing.SkipHeights(ChangeDelay/5 + 1)
	uassert.Equal(t, 1, ApplyChanges(cross(cur)))
	uassert.Equal(t, 1, Quorum())
	// cancel drops a queued change
	SetQuorum(cross(cur), 2)
	cid := SetQuorum(cross(cur), 1)
	CancelChange(cross(cur), cid)
	testing.SkipHeights(ChangeDelay/5 + 1)
	ApplyChanges(cross(cur))
	uassert.Equal(t, 2, Quorum(), "a cancelled change never applies")
	// the admin role moves in two steps
	ProposeAdmin(cross(cur), outside)
	testing.SetRealm(testing.NewUserRealm(rep1))
	uassert.AbortsWithMessage(t, cur, "only the proposed admin can accept", func() { AcceptAdmin(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(outside))
	AcceptAdmin(cross(cur))
	a, _ := Admin()
	uassert.Equal(t, outside, a)
	SetKeepRounds(cross(cur), MaxKeepRounds) // the new admin can act
	ProposeAdmin(cross(cur), admin)
	testing.SetRealm(testing.NewUserRealm(admin))
	AcceptAdmin(cross(cur))
}

func TestRenderPages(cur realm, t *testing.T) {
	setup(cur, t)
	home := Render("")
	uassert.True(t, strings.Contains(home, "# Kimchi Board"))
	uassert.True(t, strings.Contains(Render("asset/BTC"), "BTC kimchi premium"))
	uassert.True(t, strings.Contains(Render("asset/DOGE"), "Not found"))
	reps := Render("reporters")
	uassert.True(t, strings.Contains(reps, "rep1"))
	// rep3 sent the wild BTC price in the lifecycle test: one starred report
	uassert.True(t, strings.Contains(reps, "| 1 of "), "starred count must show")
	uassert.True(t, strings.Contains(Render("round/x"), "Not found"))
}

func TestRawWindowKeepsSummaries(cur realm, t *testing.T) {
	setup(cur, t)
	// each test starts from the same block time while realm state carries
	// over, so start far past the rounds the other tests used
	testing.SkipHeights(500 * RoundSeconds / 5)
	var first int64
	for k := 0; k < RawRounds+2; k++ {
		now := time.Now().Unix()
		id := submitAs(cur, rep1, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
		submitAs(cur, rep2, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
		if k == 0 {
			first = id
		}
		testing.SkipHeights(RoundSeconds / 5)
	}
	old := Render("round/" + strconv.FormatInt(first, 10))
	uassert.True(t, strings.Contains(old, "Raw reports are kept for the newest"), "old round must drop its raw reports")
	uassert.Equal(t, 2, ReportCount(first), "the count survives")
	ppm, ok := PremiumAt("BTC", "upbit", first)
	uassert.True(t, ok, "the summary stays readable")
	uassert.Equal(t, int64(20_000), ppm)
	latest := Render("round/" + strconv.FormatInt(LatestRound(), 10))
	uassert.True(t, strings.Contains(latest, "| rep1 |") || strings.Contains(latest, " rep1 |"), "recent round keeps raw reports")
	home := Render("")
	uassert.True(t, strings.Contains(home, "data:image/svg+xml;base64,"), "home draws the chart once there are two confirmed rounds")
}

func TestChartStaysSmallOnWildValues(cur realm, t *testing.T) {
	// a round with an absurd premium (a mis-scaled price) must still draw
	// with a handful of gridlines, not thousands
	series := []*Round{
		{ID: 1, Updated: 600, UpbitPPM: [nAssets]int64{20_000, 20_000, 20_000, 20_000}, USDTPPM: 20_000},
		{ID: 2, Updated: 1200, UpbitPPM: [nAssets]int64{9_000_000_000_000, -999_999, 20_000, 20_000}, USDTPPM: 20_000},
	}
	img := chartSVG(series)
	enc := strings.TrimSuffix(strings.TrimPrefix(img, "![Upbit premium by round](data:image/svg+xml;base64,"), ")")
	svg, err := base64.StdEncoding.DecodeString(enc)
	uassert.NoError(t, err)
	lines := strings.Count(string(svg), "<line ")
	uassert.True(t, lines >= 3 && lines <= 12, "gridlines: "+strconv.Itoa(lines))
}

func TestQuorumRaiseKeepsConfirmedRounds(cur realm, t *testing.T) {
	setup(cur, t)
	testing.SkipHeights(900 * RoundSeconds / 5)
	now := time.Now().Unix()
	id := submitAs(cur, rep1, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	submitAs(cur, rep2, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	testing.SetRealm(testing.NewUserRealm(admin))
	SetQuorum(cross(cur), 3)
	submitAs(cur, rep3, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	uassert.Equal(t, id, LatestRound())
	_, ok := PremiumAt("BTC", "upbit", id)
	uassert.True(t, ok, "a confirmed round stays confirmed after the quorum is raised")
	testing.SetRealm(testing.NewUserRealm(admin))
	SetQuorum(cross(cur), 2)
	uassert.AbortsContains(t, cur, "keep rounds must be between", func() { SetKeepRounds(cross(cur), MaxKeepRounds+1) })
}

func TestFullHistoryRenders(cur realm, t *testing.T) {
	setup(cur, t)
	testing.SkipHeights(1200 * RoundSeconds / 5)
	for k := 0; k < MaxKeepRounds+6; k++ {
		now := time.Now().Unix()
		submitAs(cur, rep1, payload(now, 1400, 142_800_000+int64(k)*10_000, 142_660_000, 100_000))
		submitAs(cur, rep2, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
		submitAs(cur, rep3, payload(now, 1401, 142_810_000, 142_670_000, 100_010))
		testing.SkipHeights(RoundSeconds / 5)
	}
	uassert.Equal(t, MaxKeepRounds, len(order), "history is capped")
	uassert.True(t, strings.Contains(Render(""), "data:image/svg+xml"))
	uassert.True(t, strings.Contains(Render("asset/BTC"), "BTC kimchi premium"))
	uassert.True(t, strings.Contains(Render("reporters"), "rep1"))
	uassert.True(t, strings.Contains(Render("round/"+strconv.FormatInt(order[0], 10)), "keeps its medians and premiums"))
}

// The GasProbe tests each render one page on the full history left by
// TestFullHistoryRenders (144 rounds of 3 reports), so the GAS line that
// `gno test -v` prints for each is that page's render cost.
func TestGasProbeHome(cur realm, t *testing.T)      { Render("") }
func TestGasProbeAsset(cur realm, t *testing.T)     { Render("asset/BTC") }
func TestGasProbeReporters(cur realm, t *testing.T) { Render("reporters") }
func TestGasProbeRound(cur realm, t *testing.T) {
	Render("round/" + strconv.FormatInt(order[len(order)-2], 10))
}

// TestGasProbeSubmit sends the first report of a new round on that full
// history: the costliest write, since it also folds and judges the round
// before. `gno test -v` prints its gas.
func TestGasProbeSubmit(cur realm, t *testing.T) {
	testing.SkipHeights(RoundSeconds / 5)
	submitAs(cur, rep1, payload(time.Now().Unix(), 1400, 142_800_000, 142_660_000, 100_000))
}

// These run after the gas probes, so their rounds do not change the full
// history the probes measure.

func TestTwoReportsMustAgree(cur realm, t *testing.T) {
	setup(cur, t)
	testing.SkipHeights(300 * RoundSeconds / 5)
	now := time.Now().Unix()
	id := submitAs(cur, rep1, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	// 5% apart: the midpoint is 2.4% from each, so the round waits
	submitAs(cur, rep2, payload(now, 1400, 150_000_000, 142_660_000, 100_000))
	_, ok := PremiumAt("BTC", "upbit", id)
	uassert.False(t, ok, "two reports that disagree must not confirm")
	submitAs(cur, rep3, payload(now, 1400, 142_810_000, 142_660_000, 100_000))
	ppm, ok := PremiumAt("BTC", "upbit", id)
	uassert.True(t, ok, "a third report settles it")
	// median of three is the honest 142,810,000
	uassert.Equal(t, int64(20_071), ppm)
}

func TestBenchAndRestore(cur realm, t *testing.T) {
	setup(cur, t)
	testing.SkipHeights(700 * RoundSeconds / 5)
	drill := testutils.TestAddress("drill")
	testing.SetRealm(testing.NewUserRealm(admin))
	AddReporter(cross(cur), drill, "drill", "BTC abroad +5% on purpose")
	testing.SkipHeights(ChangeDelay/5 + 1)
	round := func(drillUSD int64) int64 {
		now := time.Now().Unix()
		id := submitAs(cur, rep1, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
		submitAs(cur, rep2, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
		submitAs(cur, rep3, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
		submitAs(cur, drill, payload(now, 1400, 142_800_000, 142_660_000, drillUSD))
		testing.SkipHeights(RoundSeconds / 5)
		return id
	}
	for k := 0; k < BenchAfter; k++ {
		round(105_000)
	}
	round(105_000) // its first round starts: the BenchAfter-th one is judged
	_, _, benched := ReporterState(drill)
	uassert.True(t, benched, "starred three rounds in a row: benched")
	id := round(105_000)
	rd, _ := loadRound(id)
	uassert.Equal(t, 4, rd.NReports)
	uassert.Equal(t, 3, rd.NUsed, "the benched key is left out")
	uassert.True(t, strings.Contains(Render("round/"+strconv.FormatInt(id, 10)), "benched"), "the round page says so")
	for k := 0; k < BenchAfter+1; k++ {
		round(100_000)
	}
	_, _, benched = ReporterState(drill)
	uassert.False(t, benched, "clean three rounds in a row: back")
	testing.SetRealm(testing.NewUserRealm(admin))
	RemoveReporter(cross(cur), drill)
}

func TestPremiumsMustAgree(cur realm, t *testing.T) {
	setup(cur, t)
	testing.SkipHeights(400 * RoundSeconds / 5)
	now := time.Now().Unix()
	id := submitAs(cur, rep1, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	// every field within 2% of the midpoint, but won up 3% and dollar down
	// 3%: the premium this report implies is about 6 points higher
	submitAs(cur, rep2, payload(now, 1400, 147_084_000, 142_660_000, 97_000))
	_, ok := PremiumAt("BTC", "upbit", id)
	uassert.False(t, ok, "premiums 6 points apart must wait for a third report")
	submitAs(cur, rep3, payload(now, 1400, 142_810_000, 142_660_000, 100_000))
	_, ok = PremiumAt("BTC", "upbit", id)
	uassert.True(t, ok)
}

func TestRemoveDropsQueuedChanges(cur realm, t *testing.T) {
	setup(cur, t)
	testing.SkipHeights(1500 * RoundSeconds / 5)
	testing.SetRealm(testing.NewUserRealm(admin))
	// a rename of rep2 is queued, then rep2 is removed: the rename must not revive it
	AddReporter(cross(cur), rep2, "rep2 renamed", "kraken + open.er-api")
	RemoveReporter(cross(cur), rep2)
	testing.SkipHeights(ChangeDelay/5 + 1)
	uassert.Equal(t, 0, ApplyChanges(cross(cur)))
	_, active, _ := ReporterState(rep2)
	uassert.False(t, active, "a removed key stays removed")
	// a queued lower quorum is dropped by a later raise
	SetQuorum(cross(cur), 1)
	SetQuorum(cross(cur), 3)
	testing.SkipHeights(ChangeDelay/5 + 1)
	ApplyChanges(cross(cur))
	uassert.Equal(t, 3, Quorum())
	// a removed key's report in the round in progress stops counting at once
	now := time.Now().Unix()
	AddReporter(cross(cur), rep2, "rep2", "kraken + open.er-api")
	SetQuorum(cross(cur), 3)
	testing.SkipHeights(ChangeDelay/5 + 1)
	ApplyChanges(cross(cur))
	now = time.Now().Unix()
	id := submitAs(cur, rep1, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	submitAs(cur, rep2, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	testing.SetRealm(testing.NewUserRealm(admin))
	RemoveReporter(cross(cur), rep2)
	submitAs(cur, rep3, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	_, ok := PremiumAt("BTC", "upbit", id)
	uassert.False(t, ok, "with rep2 removed only two reports count, short of quorum 3")
	// put things back
	testing.SetRealm(testing.NewUserRealm(admin))
	AddReporter(cross(cur), rep2, "rep2", "kraken + open.er-api")
	SetQuorum(cross(cur), 2)
	testing.SkipHeights(ChangeDelay/5 + 1)
	ApplyChanges(cross(cur))
	_, active, _ = ReporterState(rep2)
	uassert.True(t, active)
	uassert.Equal(t, 2, Quorum())
}

func TestOrderDoesNotMatter(cur realm, t *testing.T) {
	setup(cur, t)
	testing.SkipHeights(1700 * RoundSeconds / 5)
	a := func(now int64) string { return payload(now, 1400, 142_800_000, 142_660_000, 100_000) }
	b := func(now int64) string { return payload(now, 1402, 142_900_000, 142_700_000, 100_050) }
	c := func(now int64) string { return payload(now, 1401, 160_000_000, 142_680_000, 100_025) }
	now := time.Now().Unix()
	first := submitAs(cur, rep1, a(now))
	submitAs(cur, rep2, b(now))
	submitAs(cur, rep3, c(now))
	testing.SkipHeights(RoundSeconds / 5)
	now = time.Now().Unix()
	second := submitAs(cur, rep3, c(now))
	submitAs(cur, rep1, a(now))
	submitAs(cur, rep2, b(now))
	p1, ok1 := PremiumAt("BTC", "upbit", first)
	p2, ok2 := PremiumAt("BTC", "upbit", second)
	uassert.True(t, ok1 && ok2)
	uassert.Equal(t, p1, p2, "the same three reports in another order give the same premium")
	u1, b1, d1, f1, _ := Prices("BTC", first)
	u2, b2, d2, f2, _ := Prices("BTC", second)
	uassert.Equal(t, u1, u2)
	uassert.Equal(t, b1, b2)
	uassert.Equal(t, d1, d2)
	uassert.Equal(t, f1, f2)
	// the wild 160,000,000 never becomes the median
	uassert.Equal(t, int64(14_290_000_000), u1)
	// the round page shows the premium worked out from the medians
	uassert.True(t, strings.Contains(Render("round/"+strconv.FormatInt(first, 10)), "From the medians as stored: BTC on Upbit 142,900,000 / (100,025 x 1,401) - 1 = +19,730 ppm"))
}

func TestBenchedKeyComesBackWithThreeKeys(cur realm, t *testing.T) {
	setup(cur, t)
	testing.SkipHeights(2000 * RoundSeconds / 5)
	odd := testutils.TestAddress("odd")
	testing.SetRealm(testing.NewUserRealm(admin))
	RemoveReporter(cross(cur), rep3) // three keys in all: rep1, rep2, odd
	AddReporter(cross(cur), odd, "odd", "a key that goes wrong for a while")
	testing.SkipHeights(ChangeDelay/5 + 1)
	round := func(oddUSD int64) int64 {
		now := time.Now().Unix()
		id := submitAs(cur, rep1, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
		submitAs(cur, rep2, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
		submitAs(cur, odd, payload(now, 1400, 142_800_000, 142_660_000, oddUSD))
		testing.SkipHeights(RoundSeconds / 5)
		return id
	}
	for k := 0; k < BenchAfter+1; k++ {
		round(105_000)
	}
	_, _, benched := ReporterState(odd)
	uassert.True(t, benched, "wrong three rounds in a row: benched")
	// now only two reports are used; the benched key is still judged against them
	for k := 0; k < BenchAfter+1; k++ {
		round(100_000)
	}
	_, _, benched = ReporterState(odd)
	uassert.False(t, benched, "right three rounds in a row, judged against the two used reports: back")
	// put things back
	testing.SetRealm(testing.NewUserRealm(admin))
	RemoveReporter(cross(cur), odd)
	AddReporter(cross(cur), rep3, "rep3", "bitstamp + currency-api")
	testing.SkipHeights(ChangeDelay/5 + 1)
	ApplyChanges(cross(cur))
}

func TestRemovalDoesNotRewriteAConfirmedRound(cur realm, t *testing.T) {
	setup(cur, t)
	testing.SkipHeights(2300 * RoundSeconds / 5)
	now := time.Now().Unix()
	id := submitAs(cur, rep1, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	submitAs(cur, rep2, payload(now, 1400, 142_900_000, 142_700_000, 100_050))
	before, ok := PremiumAt("BTC", "upbit", id)
	uassert.True(t, ok)
	testing.SetRealm(testing.NewUserRealm(admin))
	RemoveReporter(cross(cur), rep2)
	after, ok := PremiumAt("BTC", "upbit", id)
	uassert.True(t, ok, "still confirmed")
	uassert.Equal(t, before, after, "an admin removal does not move a confirmed round")
	// put things back
	AddReporter(cross(cur), rep2, "rep2", "kraken + open.er-api")
	testing.SkipHeights(ChangeDelay/5 + 1)
	ApplyChanges(cross(cur))
	_, active, _ := ReporterState(rep2)
	uassert.True(t, active)
}

func TestReportsMustComeFromTheKeyItself(cur realm, t *testing.T) {
	setup(cur, t)
	// a realm calling Submit on a key's behalf is refused
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/proxy"))
	uassert.AbortsContains(t, cur, "reports must come straight from a reporter key", func() {
		Submit(cross(cur), payload(time.Now().Unix(), 1400, 142_800_000, 142_660_000, 100_000))
	})
}

func TestBenchHistoryIsKept(cur realm, t *testing.T) {
	// the bench tests above left events behind; the reporters page lists them
	page := Render("reporters")
	uassert.True(t, strings.Contains(page, "## Bench history"))
	uassert.True(t, strings.Contains(page, "| benched |"), "a bench event is listed")
	uassert.True(t, strings.Contains(page, "| back |"), "a return event is listed")
}

func TestPagesListKeysByName(cur realm, t *testing.T) {
	setup(cur, t)
	// reports arrive out of name order; the pages list keys by name
	testing.SkipHeights(RoundSeconds / 5)
	now := time.Now().Unix()
	id := submitAs(cur, rep3, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	submitAs(cur, rep1, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	submitAs(cur, rep2, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	page := Render("round/" + strconv.FormatInt(id, 10))
	uassert.True(t, strings.Contains(page, "| Field | rep1 | rep2 | rep3 | **median** |"), "round page columns in name order")
	rp := Render("reporters")
	uassert.True(t, strings.Index(rp, "**rep1**") < strings.Index(rp, "**rep2**") && strings.Index(rp, "**rep2**") < strings.Index(rp, "**rep3**"), "reporters in name order")
	uassert.True(t, strings.Contains(rp, "| rep2 | kraken + open.er-api |"), "sources in their own table")
}
