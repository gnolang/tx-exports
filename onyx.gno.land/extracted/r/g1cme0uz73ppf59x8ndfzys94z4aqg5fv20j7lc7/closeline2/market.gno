package closeline2

import (
	"chain"
	"math"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1cme0uz73ppf59x8ndfzys94z4aqg5fv20j7lc7/pmamm"
	"gno.land/r/g1cme0uz73ppf59x8ndfzys94z4aqg5fv20j7lc7/feed"
)

const (
	KindAbove = "above" // does the average price end at or above a level?
	KindVol   = "vol"   // does realized volatility end at or above a strike?

	StatusOpen    = "open"
	StatusSettled = "settled"
)

// Market is one YES/NO question with its pool.
type Market struct {
	ID    uint64
	Kind  string
	Asset string
	Tier  string
	Round string // the round it belongs to, e.g. "weekly-2026-12-18"
	Label string // the deadline in words, e.g. "Fri 18 Dec 4:00 PM ET"

	LevelE8   int64 // above: the level, price×1e8
	StrikeBps int64 // vol: yearly realized volatility strike, 4500 = 45%

	Deadline   int64 // unix seconds
	WindowSecs int64 // above: the settlement window; vol: how long each boundary price is averaged
	Start      int64 // vol: start of the measured period
	BucketSecs int64 // vol: time between boundary prices
	TradingEnd int64 // trading stops here

	Creator       address
	OpenedAt      int64
	Seed          int64
	OpenChanceBps int64  // the starting price, 10000 = 100%
	SigmaBps      int64  // the volatility the opener priced with (information only)
	SigmaSource   string // where that volatility came from

	// Pool: X YES and Y NO tickets, liquidity L = L0·√(TradingEnd − t).
	X, Y        int64
	L0          float64
	LastAccrual int64

	Sets    int64 // complete sets outstanding: dollars held to pay winners
	Fees    int64 // trading fees, paid to the creator at settlement
	Volume  int64
	Trades  int
	Holders int

	positions *avl.Tree // address -> *Position

	Status    string
	Result    string // "YES", "NO" or "VOID"
	ReceiptID uint64
}

// Position is what one address holds in one market.
type Position struct {
	Yes, No  int64
	Spent    int64 // dollars paid in (fees included)
	Received int64 // dollars taken out by selling
	Payout   int64 // dollars paid at settlement
}

var (
	markets  = avl.NewTree() // padded id -> *Market
	groups   = avl.NewTree() // group key -> []uint64 (markets that settle together)
	nextID   uint64
	openList = avl.NewTree() // padded id -> true, for markets not yet settled
)

func idKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func getMarket(id uint64) *Market {
	m, ok := markets.Get(idKey(id)).(*Market)
	if !ok || m == nil {
		panic(ufmt.Sprintf("closeline: no market #%d", id))
	}
	return m
}

func (m *Market) groupKey() string {
	return ufmt.Sprintf("%s|%s|%d|%d|%d|%d", m.Kind, m.Asset, m.Deadline, m.WindowSecs, m.Start, m.BucketSecs)
}

// Name is the market's question in a few words.
func (m *Market) Name() string {
	if m.Kind == KindVol {
		return ufmt.Sprintf("%s volatility ≥ %s · %s", m.Asset, pct(m.StrikeBps), m.Label)
	}
	return ufmt.Sprintf("%s ≥ %s · %s", m.Asset, feed.FormatE8(m.LevelE8), m.Label)
}

func pct(bps int64) string {
	if bps%100 == 0 {
		return strconv.FormatInt(bps/100, 10) + "%"
	}
	return strconv.FormatFloat(float64(bps)/100, 'f', -1, 64) + "%"
}

// ---- opening ----

// OpenAbove opens "will ASSET's average price over the last windowSecs before the
// deadline be at or above the level?". The caller seeds the pool with `seed` test
// dollars and picks the starting chance (priceBps, 100–9900). Anyone can open one.
func OpenAbove(cur realm, asset string, levelE8, deadline, windowSecs, priceBps, seed int64, round, label string, sigmaBps int64, sigmaSource string) uint64 {
	assertOpen()
	if levelE8 <= 0 {
		panic("closeline: the level must be positive")
	}
	if windowSecs < 60 || windowSecs > 3600 {
		panic("closeline: the settlement window must be 1 to 60 minutes")
	}
	m := &Market{
		Kind: KindAbove, Asset: asset, LevelE8: levelE8, Deadline: deadline,
		WindowSecs: windowSecs, TradingEnd: deadline - windowSecs,
	}
	return open(cur, m, priceBps, seed, round, label, sigmaBps, sigmaSource)
}

// OpenVol opens "will ASSET's realized volatility from start to deadline be at or
// above strikeBps a year?". Realized volatility is measured from boundary prices
// every bucketSecs, each the average of the prices in the avgSecs before it.
func OpenVol(cur realm, asset string, strikeBps, start, deadline, bucketSecs, avgSecs, priceBps, seed int64, round, label string, sigmaBps int64, sigmaSource string) uint64 {
	assertOpen()
	if strikeBps <= 0 || strikeBps > 100_000 {
		panic("closeline: bad volatility strike")
	}
	if bucketSecs < 60 || avgSecs < 30 || avgSecs > bucketSecs {
		panic("closeline: bad volatility buckets")
	}
	n := (deadline - start) / bucketSecs
	if (deadline-start)%bucketSecs != 0 || n < 4 || n > 400 {
		panic("closeline: the period must be 4 to 400 whole buckets")
	}
	m := &Market{
		Kind: KindVol, Asset: asset, StrikeBps: strikeBps, Start: start, Deadline: deadline,
		WindowSecs: avgSecs, BucketSecs: bucketSecs, TradingEnd: deadline - bucketSecs,
	}
	return open(cur, m, priceBps, seed, round, label, sigmaBps, sigmaSource)
}

func open(cur realm, m *Market, priceBps, seed int64, round, label string, sigmaBps int64, sigmaSource string) uint64 {
	t := now()
	if !feed.Listed(m.Asset) {
		panic("closeline: " + m.Asset + " is not in the price log")
	}
	if m.TradingEnd-t < 300 {
		panic("closeline: trading must stay open for at least 5 minutes")
	}
	if m.Deadline-t > 15*24*3600 {
		panic("closeline: deadlines are at most 15 days away")
	}
	if priceBps < 100 || priceBps > 9900 {
		panic("closeline: the starting chance must be 1% to 99%")
	}
	if seed < MinSeed {
		panic("closeline: the starting pool must be at least $10")
	}
	if len(label) > 40 || len(round) > 40 || len(sigmaSource) > 60 {
		panic("closeline: label too long")
	}
	who := caller(cur)
	collect(who, seed)

	// Mint `seed` complete sets. The pool takes the reserves for the starting price;
	// the bigger reserve uses the whole seed and the rest goes to the creator.
	p := float64(priceBps) / 10_000
	lNow := pmamm.LiquidityFor(p, float64(seed))
	fx, fy := pmamm.Reserves(p, lNow)
	m.X = int64(math.Min(math.Floor(fx), float64(seed)))
	m.Y = int64(math.Min(math.Floor(fy), float64(seed)))
	m.L0 = lNow / math.Sqrt(float64(m.TradingEnd-t))
	m.LastAccrual = t
	m.Sets = seed
	m.Seed = seed
	m.Creator = who
	m.OpenedAt = t
	m.OpenChanceBps = priceBps
	m.SigmaBps = sigmaBps
	m.SigmaSource = sigmaSource
	m.Round = round
	m.Label = label
	m.Status = StatusOpen
	m.positions = avl.NewTree()
	pos := m.position(who)
	pos.Yes = seed - m.X
	pos.No = seed - m.Y
	pos.Spent = seed

	nextID++
	m.ID = nextID
	markets.Set(idKey(m.ID), m)
	openList.Set(idKey(m.ID), true)
	key := m.groupKey()
	ids, _ := groups.Get(key).([]uint64)
	groups.Set(key, append(ids, m.ID))
	chain.Emit("Open", "id", strconv.FormatUint(m.ID, 10), "kind", m.Kind, "asset", m.Asset, "creator", who.String())
	return m.ID
}

func (m *Market) position(who address) *Position {
	if p, ok := m.positions.Get(who.String()).(*Position); ok && p != nil {
		return p
	}
	p := &Position{}
	m.positions.Set(who.String(), p)
	m.Holders++
	return p
}

// ---- the pool over time ----

// liquidity at time t.
func (m *Market) liquidity(t int64) float64 {
	if t > m.TradingEnd {
		t = m.TradingEnd
	}
	return pmamm.DecayedLiquidity(m.L0, m.TradingEnd-t)
}

// accrue shrinks the pool as liquidity decays (L = L0·√(T − t)) and hands the
// released tickets to the creator, as the dynamic pm-AMM does. The price is unchanged.
func (m *Market) accrue(t int64) {
	if t > m.TradingEnd {
		t = m.TradingEnd
	}
	if t <= m.LastAccrual {
		return
	}
	scale := m.liquidity(t) / m.liquidity(m.LastAccrual)
	nx := int64(math.Floor(float64(m.X) * scale))
	ny := int64(math.Floor(float64(m.Y) * scale))
	c := m.position(m.Creator)
	c.Yes += m.X - nx
	c.No += m.Y - ny
	m.X, m.Y = nx, ny
	m.LastAccrual = t
}

// ChanceBps is the pool's price of a YES ticket now, in basis points (fractional).
func (m *Market) Chance() float64 {
	if m.Status == StatusSettled {
		switch m.Result {
		case "YES":
			return 1
		case "NO":
			return 0
		}
		return 0.5
	}
	t := now()
	l := m.liquidity(t)
	scale := l / m.liquidity(m.LastAccrual)
	return pmamm.Price(float64(m.X)*scale, float64(m.Y)*scale, l)
}

func (m *Market) assertTrading() {
	assertOpen()
	if m.Status != StatusOpen {
		panic("closeline: this market is settled")
	}
	if now() >= m.TradingEnd {
		panic("closeline: trading has stopped for this market")
	}
}

// ---- trading ----

func sideOf(s string) string {
	s = strings.ToLower(s)
	if s == "yes" || s == "above" {
		return "yes"
	}
	if s == "no" || s == "below" {
		return "no"
	}
	panic("closeline: side must be yes or no")
}

// Buy spends `amount` test dollars (units) on YES or NO tickets of market `id`, and
// fails if fewer than minOut tickets would come back. priceE8, publishTime and sig are the
// asset's price signed seconds earlier by a price signer (see quote.gno). Returns the
// tickets bought.
func Buy(cur realm, id uint64, side string, amount, minOut, priceE8, publishTime int64, sig string) int64 {
	who := caller(cur)
	m := getMarket(id)
	side = sideOf(side)
	guard(who, m, side, true, priceE8, publishTime, sig)
	return buy(who, m, side, amount, minOut)
}

func buy(who address, m *Market, side string, amount, minOut int64) int64 {
	m.assertTrading()
	if amount < MinTrade {
		panic("closeline: the smallest trade is $0.01")
	}
	t := now()
	m.accrue(t)
	fee := amount * FeeBps / 10_000
	net := amount - fee
	l := m.liquidity(t)
	var fromPool int64
	if side == "yes" {
		fromPool = int64(math.Floor(pmamm.YesOut(float64(m.X), float64(m.Y), l, float64(net))))
		if fromPool > m.X {
			fromPool = m.X
		}
	} else {
		fromPool = int64(math.Floor(pmamm.NoOut(float64(m.X), float64(m.Y), l, float64(net))))
		if fromPool > m.Y {
			fromPool = m.Y
		}
	}
	if fromPool < 0 {
		fromPool = 0
	}
	out := net + fromPool
	if out < minOut {
		panic(ufmt.Sprintf("closeline: the price moved: %s tickets, wanted at least %s", Dollars(out), Dollars(minOut)))
	}
	collect(who, amount)
	m.Sets += net
	m.Fees += fee
	p := m.position(who)
	if side == "yes" {
		m.X -= fromPool
		m.Y += net
		p.Yes += out
	} else {
		m.Y -= fromPool
		m.X += net
		p.No += out
	}
	p.Spent += amount
	m.Volume += amount
	m.Trades++
	recordTrade(who, amount)
	chain.Emit("Buy", "id", strconv.FormatUint(m.ID, 10), "side", side, "who", who.String(), "paid", strconv.FormatInt(amount, 10), "tickets", strconv.FormatInt(out, 10))
	return out
}

// Sell sells `amount` YES or NO tickets of market `id` back to the pool, and fails if
// fewer than minOut test dollars would come back. The signed price works as in Buy.
// Returns the dollars received.
func Sell(cur realm, id uint64, side string, amount, minOut, priceE8, publishTime int64, sig string) int64 {
	who := caller(cur)
	m := getMarket(id)
	m.assertTrading()
	side = sideOf(side)
	guard(who, m, side, false, priceE8, publishTime, sig)
	if amount < MinTrade {
		panic("closeline: the smallest sale is 0.01 tickets")
	}
	p := m.position(who)
	if (side == "yes" && p.Yes < amount) || (side == "no" && p.No < amount) {
		panic("closeline: you don't hold that many tickets")
	}
	t := now()
	m.accrue(t)
	l := m.liquidity(t)
	var c int64
	if side == "yes" {
		c = int64(math.Floor(pmamm.CashForYes(float64(m.X), float64(m.Y), l, float64(amount))))
		if c > m.Y {
			c = m.Y
		}
	} else {
		c = int64(math.Floor(pmamm.CashForNo(float64(m.X), float64(m.Y), l, float64(amount))))
		if c > m.X {
			c = m.X
		}
	}
	if c > amount {
		c = amount
	}
	if c <= 0 {
		panic("closeline: the pool would pay nothing for these tickets")
	}
	fee := c * FeeBps / 10_000
	out := c - fee
	if out < minOut {
		panic(ufmt.Sprintf("closeline: the price moved: $%s, wanted at least $%s", Dollars(out), Dollars(minOut)))
	}
	if side == "yes" {
		p.Yes -= amount
		m.X += amount - c
		m.Y -= c
	} else {
		p.No -= amount
		m.Y += amount - c
		m.X -= c
	}
	m.Sets -= c
	m.Fees += fee
	p.Received += out
	m.Volume += c
	m.Trades++
	recordTrade(who, c)
	pay(who, out)
	chain.Emit("Sell", "id", strconv.FormatUint(m.ID, 10), "side", side, "who", who.String(), "tickets", strconv.FormatInt(amount, 10), "received", strconv.FormatInt(out, 10))
	return out
}

// BuyBundle buys several tickets in one transaction: Protect plans, Big move and
// Stays calm. legs is "id:side:amount:minOut" entries separated by commas, all on one
// asset, whose signed price comes with the bundle; label names the bundle ("protect",
// "big-move", "stays-calm"). All legs succeed or none.
func BuyBundle(cur realm, legs, label string, priceE8, publishTime int64, sig string) string {
	who := caller(cur)
	parts := strings.Split(legs, ",")
	if len(parts) == 0 || len(parts) > 8 {
		panic("closeline: a bundle has 1 to 8 legs")
	}
	var outs []string
	var total int64
	asset := ""
	for _, leg := range parts {
		f := strings.Split(strings.TrimSpace(leg), ":")
		if len(f) != 4 {
			panic("closeline: a leg is id:side:amount:minOut")
		}
		id, err1 := strconv.ParseUint(f[0], 10, 64)
		amount, err2 := strconv.ParseInt(f[2], 10, 64)
		minOut, err3 := strconv.ParseInt(f[3], 10, 64)
		if err1 != nil || err2 != nil || err3 != nil {
			panic("closeline: bad number in a leg")
		}
		m := getMarket(id)
		if asset == "" {
			asset = m.Asset
		} else if m.Asset != asset {
			panic("closeline: a bundle's legs must all be on one asset")
		}
		side := sideOf(f[1])
		guard(who, m, side, true, priceE8, publishTime, sig)
		out := buy(who, m, side, amount, minOut)
		total += amount
		outs = append(outs, strconv.FormatInt(out, 10))
	}
	chain.Emit("Bundle", "label", label, "who", who.String(), "legs", strconv.Itoa(len(parts)), "paid", strconv.FormatInt(total, 10))
	return strings.Join(outs, ",")
}
