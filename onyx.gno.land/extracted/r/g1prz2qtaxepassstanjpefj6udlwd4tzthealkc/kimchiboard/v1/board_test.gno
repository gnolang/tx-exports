package kimchiboard

import (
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
	// re-adding re-activates
	testing.SetRealm(testing.NewUserRealm(admin))
	AddReporter(cross(cur), rep3, "rep3", "bitstamp + currency-api")
	uassert.NotAborts(t, cur, func() {
		submitAs(cur, rep3, payload(now, 1400, 142_800_000, 142_660_000, 100_000))
	})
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
