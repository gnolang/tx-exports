package vietboard

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1zuqwk6gf530ttgfkqc4f00p5ztn7nucene78dh/vbchart"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
)

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", renderHome)
	router.HandleFunc("c/{cat}", renderCategory)
	router.HandleFunc("s/{key}", renderSeries)
	router.HandleFunc("api", renderAPI)
	router.HandleFunc("about", renderAbout)
	router.SetNotFoundHandler(func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write("# Not found\n\n[← Back to VietBoard](" + realmPath + ")\n")
	})
}

// Render is the gnoweb entry point.
func Render(path string) string {
	return router.Render(path)
}

// ---------------------------------------------------------------------------
// helpers

var ict = time.FixedZone("ICT", 7*3600)

func fmtTime(unix int64) string {
	if unix <= 0 {
		return "—"
	}
	return time.Unix(unix, 0).In(ict).Format("2006-01-02 15:04") + " ICT"
}

func fmtDate(unix int64) string {
	if unix <= 0 {
		return ""
	}
	return time.Unix(unix, 0).In(ict).Format("02 Jan 2006")
}

func text(s string) string { return sanitize.InlineText(s) }

func cell(s string) string { return sanitize.TableCell(s) }

func seriesLink(key string) string { return realmPath + ":s/" + key }

func values(pts []Point) []int64 {
	out := make([]int64, len(pts))
	for i, p := range pts {
		out[i] = p.Value
	}
	return out
}

// valueAgo returns the newest point at least secs older than the latest one.
func valueAgo(s *Series, secs int64) (Point, bool) {
	n := len(s.Points)
	if n < 2 {
		return Point{}, false
	}
	target := s.Points[n-1].At - secs
	for i := n - 2; i >= 0; i-- {
		if s.Points[i].At <= target {
			return s.Points[i], true
		}
	}
	return Point{}, false
}

func fmtValue(s *Series, v int64) string {
	return vbchart.FormatFixed(v, s.Decimals)
}

// fmtWithUnit formats a value with its unit, trimming useless decimals
// for VND amounts.
func fmtWithUnit(s *Series, v int64) string {
	return fmtValue(s, v) + " " + text(s.Unit)
}

func changeCell(s *Series, from Point, ok bool) string {
	if !ok {
		return "—"
	}
	last := s.Points[len(s.Points)-1].Value
	if s.Category == "rates" {
		// rates: show the change in percentage points
		d := last - from.Value
		return vbchart.Arrow(d) + " " + vbchart.FormatSigned(d, s.Decimals) + " pp"
	}
	bps := vbchart.ChangeBps(from.Value, last)
	return vbchart.Arrow(bps) + " " + vbchart.FormatBps(bps)
}

func prevPoint(s *Series) (Point, bool) {
	n := len(s.Points)
	if n < 2 {
		return Point{}, false
	}
	return s.Points[n-2], true
}

func sibling(key string) string {
	if strings.HasSuffix(key, ".sell") {
		return strings.TrimSuffix(key, ".sell") + ".buy"
	}
	if strings.HasSuffix(key, ".buy") {
		return strings.TrimSuffix(key, ".buy") + ".sell"
	}
	return ""
}

func chartFor(s *Series, width, height int) string {
	if len(s.Points) == 0 {
		return ""
	}
	lines := []vbchart.Line{}
	if sib := getSeries(sibling(s.Key)); sib != nil && len(sib.Points) > 1 && sib.Decimals == s.Decimals {
		buy, sell := s, sib
		if strings.HasSuffix(s.Key, ".sell") {
			buy, sell = sib, s
		}
		lines = append(lines,
			vbchart.Line{Name: "sell", Color: "#c0392b", Values: values(sell.Points)},
			vbchart.Line{Name: "buy", Color: "#1f7a4d", Values: values(buy.Points)})
	} else {
		lines = append(lines, vbchart.Line{Name: s.Source, Color: colorFor(s.Category), Values: values(s.Points)})
	}
	c := vbchart.Chart{
		Title:    s.Label + " (" + s.Unit + ")",
		Width:    width,
		Height:   height,
		Lines:    lines,
		Decimals: s.Decimals,
		XStart:   fmtDate(s.Points[0].At),
		XEnd:     fmtDate(s.Points[len(s.Points)-1].At),
	}
	return c.Markdown(s.Label + " chart")
}

func colorFor(cat string) string {
	switch cat {
	case "gold":
		return "#c8930a"
	case "fx":
		return "#2364aa"
	case "fuel":
		return "#d35400"
	}
	return "#6c3483"
}

func pctCell(s *Series, from Point, ok bool) string {
	if !ok {
		return "—"
	}
	last := s.Points[len(s.Points)-1].Value
	if s.Category == "rates" {
		return vbchart.FormatSigned(last-from.Value, s.Decimals) + "pp"
	}
	return vbchart.FormatBps(vbchart.ChangeBps(from.Value, last))
}

func seriesTable(cat string) string {
	var b strings.Builder
	b.WriteString("| Item · Mục | Latest · Mới nhất | Prev | 7 days | 30 days | Trend |\n")
	b.WriteString("|---|--:|--:|--:|--:|:-:|\n")
	rows := 0
	for _, k := range order {
		s := getSeries(k)
		if s.Category != cat || len(s.Points) == 0 {
			continue
		}
		last := s.Points[len(s.Points)-1]
		p, okp := prevPoint(s)
		w, okw := valueAgo(s, 7*86400)
		m, okm := valueAgo(s, 30*86400)
		b.WriteString("| [" + cell(s.Label) + "](" + seriesLink(s.Key) + ") | **" +
			fmtValue(s, last.Value) + "** " + cell(shortUnit(s.Unit)) + " | " +
			pctCell(s, p, okp) + " | " + pctCell(s, w, okw) + " | " + pctCell(s, m, okm) + " | " +
			vbchart.SparkSVG(values(s.Points), 96, 24, colorFor(s.Category)) + " |\n")
		rows++
	}
	if rows == 0 {
		return "_No data yet · Chưa có dữ liệu._\n"
	}
	return b.String()
}

// shortUnit keeps table cells narrow.
func shortUnit(u string) string {
	switch u {
	case "VND/lượng":
		return "₫"
	case "VND":
		return "₫"
	case "VND/liter":
		return "₫/l"
	}
	return u
}

// ---------------------------------------------------------------------------
// insights

func latestOf(key string) (*Series, Point, bool) {
	s := getSeries(key)
	if s == nil || len(s.Points) == 0 {
		return nil, Point{}, false
	}
	return s, s.Points[len(s.Points)-1], true
}

func insights() string {
	var b strings.Builder
	// gold premium
	if bps, ok := PremiumBps(); ok {
		_, sjc, _ := latestOf(KeySJCBarSell)
		_, world, _ := latestOf(KeyWorldGoldVnd)
		b.WriteString("- 🪙 **Gold premium · Chênh lệch vàng:** an SJC bar costs **" + vbchart.FormatBps(bps) +
			"** more than world gold (≈ " + vbchart.Compact(sjc.Value-world.Value, 0) + " ₫ per lượng).\n")
	}
	// SJC buy/sell spread
	if _, sell, ok := latestOf(KeySJCBarSell); ok {
		if _, buy, ok2 := latestOf(KeySJCBarBuy); ok2 {
			b.WriteString("- 🔁 **SJC spread · Chênh mua–bán:** buy at " + vbchart.Compact(sell.Value, 0) + ", sell back at " +
				vbchart.Compact(buy.Value, 0) + ": a round trip costs **" + vbchart.FormatBps(vbchart.ChangeBps(sell.Value, buy.Value)) + "**.\n")
		}
	}
	// cheapest USD (ties listed together)
	best := int64(0)
	quotes := []string{}
	type q struct {
		bank string
		v    int64
	}
	qs := []q{}
	for _, k := range []string{KeyVcbUsdSell, KeyBidvUsdSell, KeyTcbUsdSell} {
		s, p, ok := latestOf(k)
		if !ok {
			continue
		}
		quotes = append(quotes, text(s.Source)+" "+fmtValue(s, p.Value))
		qs = append(qs, q{s.Source, p.Value})
		if best == 0 || p.Value < best {
			best = p.Value
		}
	}
	if len(qs) > 1 {
		winners := []string{}
		for _, x := range qs {
			if x.v == best {
				winners = append(winners, text(x.bank))
			}
		}
		b.WriteString("- 💵 **Cheapest USD · Mua USD rẻ nhất:** **" + strings.Join(winners, " = ") + "** (" + strings.Join(quotes, " · ") + " ₫).\n")
	}
	// best 12m deposit
	bestRate, bestRateBank := int64(-1), ""
	var rs *Series
	for _, k := range []string{KeyVcb12m, KeyBidv12m} {
		s, p, ok := latestOf(k)
		if !ok {
			continue
		}
		if p.Value > bestRate {
			bestRate, bestRateBank, rs = p.Value, s.Source, s
		}
	}
	if bestRateBank != "" {
		b.WriteString("- 🏦 **Best 12-month deposit · Lãi 12 tháng cao nhất:** **" + text(bestRateBank) + " " + fmtValue(rs, bestRate) + "%/yr**.\n")
	}
	// gold in fuel / dollars
	if _, sjc, ok := latestOf(KeySJCBarSell); ok {
		if fs, ron, ok2 := latestOf(KeyRon95); ok2 && ron.Value > 0 {
			chi := sjc.Value / 10
			b.WriteString("- ⛽ **1 chỉ of SJC gold = " + vbchart.FormatInt(chi/ron.Value) + " liters of " + text(fs.Label) + "**.\n")
		}
		if us, usd, ok3 := latestOf(KeyVcbUsdSell); ok3 && usd.Value > 0 {
			// usd has us.Decimals decimals
			dollars := sjc.Value * pow10(us.Decimals) / usd.Value
			b.WriteString("- 💸 **1 lượng of SJC gold = $" + vbchart.FormatInt(dollars) + "** at the Vietcombank USD rate.\n")
		}
	}
	return b.String()
}

func pow10(n int) int64 {
	p := int64(1)
	for i := 0; i < n; i++ {
		p *= 10
	}
	return p
}

func premiumChart() string {
	sjc := getSeries(KeySJCBarSell)
	world := getSeries(KeyWorldGoldVnd)
	if sjc == nil || len(sjc.Points) < 2 {
		return ""
	}
	lines := []vbchart.Line{{Name: "SJC bar sell", Color: "#c8930a", Values: values(sjc.Points)}}
	if world != nil && len(world.Points) > 1 {
		lines = append(lines, vbchart.Line{Name: "World gold in VND", Color: "#2364aa", Values: values(world.Points)})
	}
	c := vbchart.Chart{
		Title:  "Gold, VND per lượng (37.5 g)",
		Width:  720,
		Height: 240,
		Lines:  lines,
		XStart: fmtDate(sjc.Points[0].At),
		XEnd:   fmtDate(sjc.Points[len(sjc.Points)-1].At),
	}
	return c.Markdown("SJC gold vs world gold")
}

// ---------------------------------------------------------------------------
// pages

func header(b *strings.Builder) {
	b.WriteString("# 🇻🇳 VietBoard\n")
	b.WriteString("### Vietnam's everyday prices, on-chain · _Giá vàng, tỷ giá, xăng dầu, lãi suất trên Gno.land_\n\n")
	b.WriteString("[Home](" + realmPath + ") · ")
	for i, c := range Categories {
		if i > 0 {
			b.WriteString(" · ")
		}
		b.WriteString("[" + categoryIcon[c] + " " + categoryTitle[c] + "](" + realmPath + ":c/" + c + ")")
	}
	b.WriteString(" · [🎯 Calls game](" + callsPath + ") · [🧩 API](" + realmPath + ":api) · [About](" + realmPath + ":about)\n\n")
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	header(&b)
	n, pts, lastAt, lastH := Stats()
	b.WriteString("> [!NOTE]\n")
	b.WriteString("> Last update **" + fmtTime(lastAt) + "** (block " + strconv.FormatInt(lastH, 10) + ") · " +
		strconv.Itoa(n) + " series · " + strconv.Itoa(pts) + " points on-chain. Sources: SJC, PNJ, Vietcombank, BIDV, Techcombank, Petrolimex, world spot gold.\n\n")
	if n == 0 {
		b.WriteString("_Waiting for the first publish._\n")
		res.Write(b.String())
		return
	}
	b.WriteString("## ✨ Today at a glance · Hôm nay\n\n")
	b.WriteString(insights())
	b.WriteString("\n")
	if ch := premiumChart(); ch != "" {
		b.WriteString(ch + "\n\n")
	}
	for _, c := range Categories {
		b.WriteString("## " + categoryIcon[c] + " " + categoryTitle[c] + "\n\n")
		b.WriteString(unitNote[c])
		b.WriteString(seriesTable(c))
		b.WriteString("\n")
	}
	b.WriteString("## 🎯 Think you can call the next move?\n\n")
	b.WriteString("Play [**VietBoard Calls**](" + callsPath + "): predict whether SJC gold or the dollar goes up or down at the next print. Scores live on-chain.\n\n")
	b.WriteString("## 🧩 Use this data in your realm\n\n")
	b.WriteString("```go\nimport vb \"gno.land" + realmPath + "\"\n\nprice, at, ok := vb.Latest(\"gold.sjc.bar.sell\") // VND per lượng, unix time\n```\n\n")
	b.WriteString("More in the [API reference](" + realmPath + ":api).\n\n---\n")
	b.WriteString("_Data is informational, copied from public sources, and may be delayed. Not financial advice. Built by VN Data Tools._\n")
	res.Write(b.String())
}

func renderCategory(res *mux.ResponseWriter, req *mux.Request) {
	cat := req.GetVar("cat")
	if !validCategory(cat) {
		res.Write("# Unknown category\n\n[← Back to VietBoard](" + realmPath + ")\n")
		return
	}
	var b strings.Builder
	header(&b)
	b.WriteString("## " + categoryIcon[cat] + " " + categoryTitle[cat] + "\n\n")
	b.WriteString(unitNote[cat])
	b.WriteString(seriesTable(cat))
	b.WriteString("\n")
	shown := map[string]bool{}
	for _, k := range order {
		s := getSeries(k)
		if s.Category != cat || len(s.Points) < 2 || shown[k] {
			continue
		}
		shown[k] = true
		shown[sibling(k)] = true
		b.WriteString("### [" + text(s.Label) + "](" + seriesLink(k) + ")\n\n" + chartFor(s, 640, 200) + "\n\n")
	}
	res.Write(b.String())
}

func renderSeries(res *mux.ResponseWriter, req *mux.Request) {
	key := req.GetVar("key")
	s := getSeries(key)
	if s == nil {
		res.Write("# Unknown series\n\nNo series with that key. [← Back to VietBoard](" + realmPath + ")\n")
		return
	}
	var b strings.Builder
	header(&b)
	b.WriteString("## " + text(s.Label) + "\n_" + text(s.LabelVi) + "_ · `" + s.Key + "` · source **" + text(s.Source) + "**\n\n")
	if len(s.Points) == 0 {
		b.WriteString("_No data yet._\n")
		res.Write(b.String())
		return
	}
	last := s.Points[len(s.Points)-1]
	p, okp := prevPoint(s)
	b.WriteString("# " + fmtValue(s, last.Value) + " " + text(s.Unit) + "\n\n")
	b.WriteString(changeCell(s, p, okp) + " vs previous print · observed " + fmtTime(last.At) + " · block " + strconv.FormatInt(last.Height, 10) + "\n\n")
	b.WriteString(chartFor(s, 720, 260) + "\n\n")

	lo, hi := vbchart.MinMax(values(s.Points))
	var sum int64
	for _, pt := range s.Points {
		sum += pt.Value
	}
	avg := sum / int64(len(s.Points))
	w, okw := valueAgo(s, 7*86400)
	m, okm := valueAgo(s, 30*86400)
	b.WriteString("| Low | High | Average | 7 days | 30 days | Points kept / total |\n|--:|--:|--:|--:|--:|--:|\n")
	b.WriteString("| " + fmtValue(s, lo) + " | " + fmtValue(s, hi) + " | " + fmtValue(s, avg) + " | " +
		changeCell(s, w, okw) + " | " + changeCell(s, m, okm) + " | " + strconv.Itoa(len(s.Points)) + " / " + strconv.Itoa(s.Seq) + " |\n\n")

	b.WriteString("### Recent prints · Lịch sử\n\n| # | Observed | Value | Change |\n|--:|---|--:|--:|\n")
	first := s.Seq - len(s.Points) + 1
	for i := len(s.Points) - 1; i >= 0 && i >= len(s.Points)-20; i-- {
		pt := s.Points[i]
		ch := "—"
		if i > 0 {
			prev := s.Points[i-1].Value
			if s.Category == "rates" {
				ch = vbchart.FormatSigned(pt.Value-prev, s.Decimals) + " pp"
			} else {
				ch = vbchart.FormatSigned(pt.Value-prev, s.Decimals)
			}
		}
		b.WriteString("| " + strconv.Itoa(first+i) + " | " + fmtTime(pt.At) + " | " + fmtValue(s, pt.Value) + " | " + ch + " |\n")
	}
	b.WriteString("\n### Read it from Gno\n\n```go\nimport vb \"gno.land" + realmPath + "\"\n\nv, at, ok := vb.Latest(\"" + s.Key + "\") // " +
		strconv.Itoa(s.Decimals) + " decimals, " + s.Unit + "\n```\n")
	res.Write(b.String())
}

func renderAPI(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	header(&b)
	b.WriteString(`## 🧩 API reference

VietBoard is an oracle-style realm: other realms (or a ` + "`gnokey maketx run`" + ` script) read it with plain function calls.
All values are **fixed-point integers** (` + "`Decimals(key)`" + ` tells you where the point goes) so there is no float rounding.

| Function | Returns |
|---|---|
| ` + "`Latest(key string) (value, at int64, ok bool)`" + ` | newest value and the unix time it was observed |
| ` + "`ValueAt(key string, seq int) (value, at int64, ok bool)`" + ` | the point with sequence number seq (1 = first ever) |
| ` + "`Seq(key string) int`" + ` | number of points ever published |
| ` + "`History(key string, n int) []Point`" + ` | the last n points, oldest first (a copy) |
| ` + "`Decimals(key string) int`" + ` | fixed-point decimals |
| ` + "`GetInfo(key string) (Info, bool)`" + ` | labels (EN/VI), unit, source, counts |
| ` + "`Keys(category string) []string`" + ` | keys in a category: gold, fx, fuel, rates ("" = all) |
| ` + "`PremiumBps() (int64, bool)`" + ` | SJC bar premium over world gold, in basis points |
| ` + "`Snapshot() string`" + ` | every latest point as ` + "`key=value@unix`" + ` lines (one query for the whole board) |
| ` + "`Meta() string`" + ` | every series definition, one per line |
| ` + "`HistoryText(key string, n int) string`" + ` | the last n points as ` + "`value@unix`" + ` lines |

Publishing (` + "`Define`, `Publish`" + `) is limited to allow-listed publishers; ` + "`AddPublisher`, `RemovePublisher`, `TransferAdmin`" + ` are admin-only.

### Example: a realm that reacts to gold

` + "```go" + `
package goldalert

import vb "gno.land` + realmPath + `"

func Render(_ string) string {
	bps, ok := vb.PremiumBps()
	if !ok {
		return "no data"
	}
	if bps > 1500 {
		return "SJC gold is more than 15% above world gold: wait."
	}
	return "Premium is normal."
}
` + "```" + `

[VietBoard Calls](` + callsPath + `) is a live example: a prediction game that reads ` + "`Seq` and `ValueAt`" + ` to settle calls.

### All keys

| Key | Category | Decimals | Unit |
|---|---|--:|---|
`)
	for _, k := range order {
		s := getSeries(k)
		b.WriteString("| [`" + k + "`](" + seriesLink(k) + ") | " + s.Category + " | " + strconv.Itoa(s.Decimals) + " | " + cell(s.Unit) + " |\n")
	}
	res.Write(b.String())
}

func renderAbout(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	header(&b)
	b.WriteString(`## About

**Why:** In Vietnam people check gold, the dollar rate, petrol and savings rates every day, on a dozen different bank and shop websites, many of which
show only today's number. VietBoard keeps them in one place, with history, on a public chain that any app can read.

**How it works**

1. A feeder runs every few hours. It calls two public Apify actors (` + "`khanhresearch/vietnam-gold-prices`, `khanhresearch/vietnam-finance-rates`" + `) that read SJC, PNJ, Vietcombank, BIDV, Techcombank and Petrolimex.
2. It converts every number to a fixed-point integer and sends one ` + "`Publish`" + ` transaction with all changed values (unchanged values are re-published at most once a day).
3. The realm keeps the last ` + strconv.Itoa(MaxPoints) + ` points per series, refuses stale or future-dated points, and renders this dashboard with on-chain SVG charts.

Gold history before the first on-chain day was back-filled from SJC's own published daily history.

**Units:** 1 lượng (tael) = 37.5 g = 10 chỉ. FX rates are VND per unit of foreign currency. Fuel is VND per liter, zone 1, VAT included.

**Publishers:**
`)
	publishers.Iterate("", "", func(k string, _ any) bool {
		b.WriteString("- `" + k + "`\n")
		return false
	})
	b.WriteString("\nAdmin: `" + admin.String() + "`\n\nSource code: https://github.com/phunggiakhanhevn-dot/vietboard\n\n_Not financial advice. Built by VN Data Tools._\n")
	res.Write(b.String())
}
