package closeline2

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"math"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/r/g1cme0uz73ppf59x8ndfzys94z4aqg5fv20j7lc7/feed"
)

// Settlement rule v4, run by this realm.
//
// "above" markets (the average price):
//  1. The scheduled window is the last WindowSecs before the deadline. Trading
//     stopped when it opened.
//  2. A price counts if it was published inside the window (its own publish time).
//  3. The counted prices must cover the window: at least MinPrices, and no gap longer
//     than min(MaxGapSecs, window/4), counting the window's start and end.
//  4. If they do, the result is their plain average: at or above the level is YES.
//  5. If not, the first of the next MaxExtraWindows windows of the same length after
//     the deadline that passes the same check is used.
//  6. If none does, every ticket pays 50¢ (VOID).
//
// "vol" markets (realized volatility):
//  1. Boundary prices every BucketSecs from Start to the deadline, each the average
//     of the prices published in the WindowSecs before the boundary.
//  2. The first and last boundaries and at least 90% of all of them must have prices.
//  3. Realized volatility = √(Σ ln(Pj/Pi)² / years spanned), over consecutive
//     boundaries that have prices. At or above the strike is YES.
//  4. Otherwise every ticket pays 50¢ (VOID).
//
// Settlement may run SettleDelaySecs after a window ends. The price log refuses any
// price more than feed.MaxLagSecs old, so by then no price can be added inside it.
const (
	SettleDelaySecs = 90
	MaxGapSecs      = 120
	MaxExtraWindows = 4
	MinPrices       = 3
	VolMinCoverage  = 0.9
)

// Price is one price as used in a receipt.
type Price struct {
	T      int64 // publish time
	E8     int64 // price × 1e8
	Source int
}

// Boundary is one boundary price of a volatility market.
type Boundary struct {
	T     int64
	E8    int64 // average of the prices before it (0 if none)
	Count int
}

// Receipt records how a group of markets (same asset, deadline and rule) was settled.
type Receipt struct {
	ID          uint64
	Kind        string
	Asset       string
	Deadline    int64
	WindowStart int64
	WindowEnd   int64
	How         string // "scheduled", "next window 1".."4", or "void"
	Detail      string // the coverage check in words
	Prices      []Price
	AverageE8   int64      // above
	Boundaries  []Boundary // vol
	RealizedBps int64      // vol
	Markets     []uint64
	Results     []string
	Hash        string // SHA-256 of Text()
	SettledAt   int64
	SettledBy   address
	Height      int64
}

var (
	receipts      = avl.NewTree() // padded id -> *Receipt
	nextReceiptID uint64
)

type coverageResult struct {
	ok      bool
	largest int64
	limit   int64
	count   int
}

func (c coverageResult) String() string {
	return ufmt.Sprintf("%d prices, largest gap %ds (limit %ds)", c.count, c.largest, c.limit)
}

// coverage checks that published times cover [start, end] (rule v4, step 3).
func coverage(prices []Price, start, end int64) coverageResult {
	limit := int64(MaxGapSecs)
	if (end-start)/4 < limit {
		limit = (end - start) / 4
	}
	prev := start
	var largest int64
	for _, p := range prices {
		t := p.T
		if t < start {
			t = start
		}
		if t > end {
			t = end
		}
		if t-prev > largest {
			largest = t - prev
		}
		prev = t
	}
	if end-prev > largest {
		largest = end - prev
	}
	return coverageResult{ok: len(prices) >= MinPrices && largest <= limit, largest: largest, limit: limit, count: len(prices)}
}

// pricesIn copies the logged prices of an asset published in [from, to] into this
// realm's own values (the log's slice belongs to the log).
func pricesIn(asset string, from, to int64) []Price {
	src := feed.Samples(asset, from, to)
	out := make([]Price, 0, len(src))
	for _, s := range src {
		out = append(out, Price{T: s.PublishTime, E8: s.PriceE8, Source: s.Source})
	}
	return out
}

func average(prices []Price) int64 {
	var sum int64
	for _, p := range prices {
		sum += p.E8
	}
	return sum / int64(len(prices))
}

// SettleStatus says whether market `id` can be settled now, and if not, why not.
func SettleStatus(id uint64) string {
	m := getMarket(id)
	if m.Status == StatusSettled {
		return "settled"
	}
	if ready, why := readyAt(m, now()); !ready {
		return why
	}
	return "ready"
}

func readyAt(m *Market, t int64) (bool, string) {
	if t < m.Deadline+SettleDelaySecs {
		return false, ufmt.Sprintf("the window closes at %d; settle from %d", m.Deadline, m.Deadline+SettleDelaySecs)
	}
	return true, ""
}

// Settle settles market `id` and every unsettled market that shares its asset,
// deadline and rule, pays every holder, and returns the receipt id. Anyone can call it.
func Settle(cur realm, id uint64) uint64 {
	m := getMarket(id)
	if m.Status == StatusSettled {
		return m.ReceiptID
	}
	t := now()
	if ready, why := readyAt(m, t); !ready {
		panic("closeline: not yet: " + why)
	}
	var r *Receipt
	if m.Kind == KindVol {
		r = planVol(m)
	} else {
		r = planAbove(m, t)
	}
	if r == nil {
		panic("closeline: not yet: waiting for the next full window to close")
	}
	nextReceiptID++
	r.ID = nextReceiptID
	r.Kind, r.Asset, r.Deadline = m.Kind, m.Asset, m.Deadline
	r.SettledAt, r.SettledBy, r.Height = t, caller(cur), runtime.ChainHeight()

	ids, _ := groups.Get(m.groupKey()).([]uint64)
	for _, gid := range ids {
		g := getMarket(gid)
		if g.Status == StatusSettled {
			continue
		}
		res := "VOID"
		if r.How != "void" {
			if g.Kind == KindVol {
				res = yesNo(r.RealizedBps >= g.StrikeBps)
			} else {
				res = yesNo(r.AverageE8 >= g.LevelE8)
			}
		}
		r.Markets = append(r.Markets, g.ID)
		r.Results = append(r.Results, res)
		finish(g, res, r.ID)
	}
	sum := sha256.Sum256([]byte(r.Text()))
	r.Hash = hex.EncodeToString(sum[:])
	receipts.Set(idKey(r.ID), r)
	chain.Emit("Settle", "receipt", strconv.FormatUint(r.ID, 10), "asset", r.Asset, "how", r.How, "hash", r.Hash)
	return r.ID
}

func yesNo(b bool) string {
	if b {
		return "YES"
	}
	return "NO"
}

// planAbove applies the average-price rule. nil means "wait for the next window".
func planAbove(m *Market, t int64) *Receipt {
	w := m.WindowSecs
	var scheduled string
	for k := int64(0); k <= MaxExtraWindows; k++ {
		start, end := m.Deadline-w, m.Deadline
		if k > 0 {
			start, end = m.Deadline+(k-1)*w, m.Deadline+k*w
		}
		if t < end+SettleDelaySecs {
			return nil
		}
		prices := pricesIn(m.Asset, start, end)
		cov := coverage(prices, start, end)
		if k == 0 {
			scheduled = cov.String()
		}
		if cov.ok {
			how, detail := "scheduled", cov.String()
			if k > 0 {
				how = "next window " + strconv.FormatInt(k, 10)
				detail = "the scheduled window had a gap (" + scheduled + "); this window: " + cov.String()
			}
			return &Receipt{WindowStart: start, WindowEnd: end, How: how, Detail: detail, Prices: prices, AverageE8: average(prices)}
		}
	}
	return &Receipt{
		WindowStart: m.Deadline - w, WindowEnd: m.Deadline, How: "void",
		Detail: ufmt.Sprintf("no complete window: the scheduled one had a gap (%s), and so did the next %d", scheduled, MaxExtraWindows),
	}
}

// planVol applies the realized-volatility rule.
func planVol(m *Market) *Receipt {
	n := (m.Deadline - m.Start) / m.BucketSecs
	bs := make([]Boundary, 0, n+1)
	present := 0
	// Read the log once, then average the prices in the WindowSecs before each boundary.
	all := pricesIn(m.Asset, m.Start-m.WindowSecs, m.Deadline)
	j := 0
	for i := int64(0); i <= n; i++ {
		bt := m.Start + i*m.BucketSecs
		for j < len(all) && all[j].T < bt-m.WindowSecs {
			j++
		}
		var sum int64
		count := 0
		for k := j; k < len(all) && all[k].T <= bt; k++ {
			sum += all[k].E8
			count++
		}
		b := Boundary{T: bt, Count: count}
		if count > 0 {
			b.E8 = sum / int64(count)
			present++
		}
		bs = append(bs, b)
	}
	r := &Receipt{WindowStart: m.Start, WindowEnd: m.Deadline, Boundaries: bs}
	need := int(math.Ceil(VolMinCoverage * float64(n+1)))
	if bs[0].E8 == 0 || bs[n].E8 == 0 || present < need {
		r.How = "void"
		r.Detail = ufmt.Sprintf("%d of %d boundary prices (need %d, including the first and last)", present, n+1, need)
		return r
	}
	var sumSq float64
	var span int64
	last := -1
	for i, b := range bs {
		if b.E8 == 0 {
			continue
		}
		if last >= 0 {
			lr := math.Log(float64(b.E8) / float64(bs[last].E8))
			sumSq += lr * lr
			span += b.T - bs[last].T
		}
		last = i
	}
	years := float64(span) / (365.25 * 24 * 3600)
	rv := math.Sqrt(sumSq / years)
	r.RealizedBps = int64(math.Floor(rv * 10_000))
	r.How = "scheduled"
	r.Detail = ufmt.Sprintf("%d of %d boundary prices; realized volatility %s a year", present, n+1, pct(r.RealizedBps))
	return r
}

// finish settles one market: the pool goes back to its creator, and every holder is
// paid $1 a winning ticket (50¢ a ticket if VOID), in the same transaction.
func finish(m *Market, result string, receiptID uint64) {
	m.accrue(m.TradingEnd)
	c := m.position(m.Creator)
	c.Yes += m.X
	c.No += m.Y
	m.X, m.Y = 0, 0
	var paid int64
	m.positions.Iterate("", "", func(k string, v any) bool {
		p := v.(*Position)
		var out int64
		switch result {
		case "YES":
			out = p.Yes
		case "NO":
			out = p.No
		default:
			out = (p.Yes + p.No) / 2
		}
		who := address(k)
		if who == m.Creator {
			out += m.Fees
		}
		p.Payout = out
		paid += out
		pay(who, out)
		recordSettled(who, out+p.Received-p.Spent)
		return false
	})
	m.Status = StatusSettled
	m.Result = result
	m.ReceiptID = receiptID
	openList.Remove(idKey(m.ID))
	if paid > m.Sets+m.Fees {
		panic("closeline: payout exceeds what the market holds") // cannot happen; guards the invariant
	}
}

// Text is the canonical text of a receipt, the input of its fingerprint. Verify
// rebuilds it from the price log and compares the SHA-256.
func (r *Receipt) Text() string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("closeline:v%d\nkind=%s asset=%s deadline=%d window=%d-%d how=%s\n", RuleVersion, r.Kind, r.Asset, r.Deadline, r.WindowStart, r.WindowEnd, r.How))
	for _, p := range r.Prices {
		b.WriteString(ufmt.Sprintf("p %d %d %d\n", p.T, p.E8, p.Source))
	}
	for _, x := range r.Boundaries {
		b.WriteString(ufmt.Sprintf("b %d %d %d\n", x.T, x.E8, x.Count))
	}
	if r.Kind == KindVol {
		b.WriteString(ufmt.Sprintf("realized=%d\n", r.RealizedBps))
	} else {
		b.WriteString(ufmt.Sprintf("average=%d\n", r.AverageE8))
	}
	for i, id := range r.Markets {
		b.WriteString(ufmt.Sprintf("m %d %s\n", id, r.Results[i]))
	}
	return b.String()
}

func getReceipt(id uint64) *Receipt {
	r, ok := receipts.Get(idKey(id)).(*Receipt)
	if !ok || r == nil {
		panic(ufmt.Sprintf("closeline: no receipt #%d", id))
	}
	return r
}
