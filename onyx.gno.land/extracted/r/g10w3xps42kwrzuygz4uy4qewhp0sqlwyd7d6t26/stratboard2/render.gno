package stratboard2

import (
	"sort"
	"strconv"
	"strings"

	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g10w3xps42kwrzuygz4uy4qewhp0sqlwyd7d6t26/metrics"
)

const (
	colBacktest = "#8a8f98"
	colLive     = "#1f7a4d"
	colLoss     = "#b3261e"
	listLimit   = 50
)

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", renderHome)
	router.HandleFunc("s/{id}", renderStrategy)
	router.HandleFunc("a/{addr}", renderAuthor)
}

// Render serves the board in gnoweb.
func Render(path string) string {
	return router.Render(path)
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# Stratboard\n\n")
	b.WriteString("A public track record for trading strategies. A backtest can be tuned until it looks perfect. ")
	b.WriteString("Here every strategy is published with its backtest, and after that only **live** returns can be added, ")
	b.WriteString("each one stamped with the block height. The **gap** column shows how much of the backtest Sharpe survived live trading.\n\n")
	b.WriteString(ufmt.Sprintf("[Publish a strategy](%s) · %d strategies\n\n", helpLink("Publish", ""), strategies.Size()))

	sortKey := req.Query.Get("sort")
	if sortKey == "" {
		sortKey = "live"
	}
	b.WriteString("Sort by: " + sortLinks(sortKey) + "\n\n")

	list := sortedStrategies(sortKey)
	if len(list) == 0 {
		b.WriteString("_No strategies yet. Be the first to publish one._\n")
		res.Write(b.String())
		return
	}
	b.WriteString("| # | Strategy | Market | Backtest Sharpe | Live Sharpe | Gap | Live periods | Live return | Endorsed |\n")
	b.WriteString("|---|---|---|---|---|---|---|---|---|\n")
	for i, s := range list {
		if i >= listLimit {
			break
		}
		st := s.stats()
		live, gap, liveRet := "—", "—", "—"
		if st.LivePeriods >= 2 {
			live = metrics.FormatX100(st.LiveSharpe)
			gap = metrics.FormatX100(st.LiveSharpe - st.BacktestSharpe)
			liveRet = metrics.FormatBP(st.LiveReturn)
		}
		b.WriteString(ufmt.Sprintf("| %d | [%s](%s) | %s | %s | %s | %s | %d | %s | %d |\n",
			i+1, clean(s.Name), strategyLink(s.ID), clean(s.Market),
			metrics.FormatX100(st.BacktestSharpe), live, gap, st.LivePeriods, liveRet, st.Endorsements))
	}
	b.WriteString("\nSharpe is annualised with a risk-free rate of 0. Live Sharpe needs at least 2 live periods.\n")
	res.Write(b.String())
}

func renderStrategy(res *mux.ResponseWriter, req *mux.Request) {
	id := req.GetVar("id")
	if !strategies.Has(id) {
		res.Write("# Not found\n\nNo strategy with id `" + clean(id) + "`. [Back to the board](" + boardLink() + ")\n")
		return
	}
	s := strategies.Get(id).(*Strategy)
	st := s.stats()

	var b strings.Builder
	b.WriteString("# " + clean(s.Name) + "\n\n")
	b.WriteString(ufmt.Sprintf("Market: **%s** · by [%s](%s) · published at block %d · %d periods per year\n\n",
		clean(s.Market), shortAddr(s.Author.String()), authorLink(s.Author.String()), s.PublishedAt, s.PeriodsPerYear))
	if s.Notes != "" {
		b.WriteString("> " + clean(s.Notes) + "\n\n")
	}

	b.WriteString(equityChart(s) + "\n\n")
	b.WriteString("Grey: backtest, as published. Green: live returns appended after publication.\n\n")

	b.WriteString("| | Backtest | Live |\n|---|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Periods | %d | %d |\n", st.BacktestPeriods, st.LivePeriods))
	b.WriteString(ufmt.Sprintf("| Total return | %s | %s |\n", metrics.FormatBP(st.BacktestReturn), liveOr(st, metrics.FormatBP(st.LiveReturn))))
	b.WriteString(ufmt.Sprintf("| Sharpe | %s | %s |\n", metrics.FormatX100(st.BacktestSharpe), liveOr(st, metrics.FormatX100(st.LiveSharpe))))
	b.WriteString(ufmt.Sprintf("| Max drawdown | %s | %s |\n", ddText(st.BacktestMaxDD), liveOr(st, ddText(st.LiveMaxDD))))
	b.WriteString(ufmt.Sprintf("| Win rate | %s | %s |\n",
		winText(metrics.WinRateBP(s.Backtest)), liveOr(st, winText(metrics.WinRateBP(s.Live)))))
	b.WriteString("\n")

	if st.LivePeriods >= 2 {
		b.WriteString(verdict(st, s.Live) + "\n\n")
	} else {
		b.WriteString("_Waiting for live results. The author adds them with AppendLive as they happen._\n\n")
	}

	b.WriteString(ufmt.Sprintf("**%s** · [Endorse this strategy](%s) · [Append live returns (author only)](%s)\n\n",
		plural(st.Endorsements, "endorsement"), helpLink("Endorse", s.ID), helpLink("AppendLive", s.ID)))

	if s.DataHash != "" {
		b.WriteString("Data hash: `" + clean(s.DataHash) + "`\n\n")
	}
	if len(s.LiveHeights) > 0 {
		b.WriteString("Live record: " + liveBatches(s) + "\n\n")
	}
	b.WriteString("[Back to the board](" + boardLink() + ")\n")
	res.Write(b.String())
}

func renderAuthor(res *mux.ResponseWriter, req *mux.Request) {
	addr := req.GetVar("addr")
	var b strings.Builder
	b.WriteString("# Strategies by " + shortAddr(clean(addr)) + "\n\n")
	if !byAuthor.Has(addr) {
		b.WriteString("_No strategies from this address._\n\n[Back to the board](" + boardLink() + ")\n")
		res.Write(b.String())
		return
	}
	for _, id := range byAuthor.Get(addr).([]string) {
		s := mustGet(id)
		st := s.stats()
		b.WriteString(ufmt.Sprintf("- [%s](%s): backtest Sharpe %s, %d live periods\n",
			clean(s.Name), strategyLink(id), metrics.FormatX100(st.BacktestSharpe), st.LivePeriods))
	}
	b.WriteString("\n[Back to the board](" + boardLink() + ")\n")
	res.Write(b.String())
}

// equityChart draws backtest (grey) then live (green) as one compounded curve.
func equityChart(s *Strategy) string {
	all := make([]int, 0, len(s.Backtest)+len(s.Live))
	all = append(all, s.Backtest...)
	all = append(all, s.Live...)
	curve := metrics.Equity(all)

	const w, h, pad = 640, 220, 12
	lo, hi := curve[0], curve[0]
	for _, v := range curve {
		if v < lo {
			lo = v
		}
		if v > hi {
			hi = v
		}
	}
	if hi == lo {
		hi = lo + 1
	}
	n := len(curve)
	xy := func(i int) string {
		x := pad + i*(w-2*pad)/(n-1)
		y := pad + int((hi-curve[i])*int64(h-2*pad)/(hi-lo))
		return strconv.Itoa(x) + "," + strconv.Itoa(y)
	}
	split := len(s.Backtest) // curve index where live starts

	var bt, lv []string
	for i := 0; i <= split; i++ {
		bt = append(bt, xy(i))
	}
	for i := split; i < n; i++ {
		lv = append(lv, xy(i))
	}

	c := svg.NewCanvas(w, h).WithViewBox(0, 0, w, h)
	c.Append(svg.NewRectangle(0, 0, w, h, "#ffffff"))
	// Starting-equity baseline.
	base := pad + int((hi-metrics.EquityScale)*int64(h-2*pad)/(hi-lo))
	baseline := svg.NewPolyline(ufmt.Sprintf("%d,%d %d,%d", pad, base, w-pad, base), "none")
	baseline.Attr = svg.BaseAttrs{Stroke: "#d0d4da", StrokeWidth: "1"}
	c.Append(baseline)

	btLine := svg.NewPolyline(strings.Join(bt, " "), "none")
	btLine.Attr = svg.BaseAttrs{Stroke: colBacktest, StrokeWidth: "2"}
	c.Append(btLine)
	if len(lv) > 1 {
		lvLine := svg.NewPolyline(strings.Join(lv, " "), "none")
		lvLine.Attr = svg.BaseAttrs{Stroke: colLive, StrokeWidth: "2.5"}
		c.Append(lvLine)
	}
	return c.Render("Equity curve of " + clean(s.Name))
}

// minLivePeriods is how many live periods a strategy needs before the board
// judges it. Fewer than that and a few quiet or lucky days decide the verdict.
const minLivePeriods = 30

func verdict(st Stats, live []int) string {
	if st.BacktestSharpe <= 0 {
		return "**Verdict:** the backtest itself was not profitable on a risk-adjusted basis."
	}
	active := 0
	for _, r := range live {
		if r != 0 {
			active++
		}
	}
	if active == 0 {
		return ufmt.Sprintf("**Verdict:** too early. The strategy has been out of the market for all %d live periods, so there is nothing to judge yet.", st.LivePeriods)
	}
	kept := st.LiveSharpe * 100 / st.BacktestSharpe
	if st.LivePeriods < minLivePeriods {
		return ufmt.Sprintf("**Verdict:** too early. %d of the %d live periods needed for a verdict; so far live Sharpe keeps %d%% of the backtest Sharpe.", st.LivePeriods, minLivePeriods, kept)
	}
	switch {
	case kept >= 80:
		return ufmt.Sprintf("**Verdict:** holding up. Live Sharpe keeps %d%% of the backtest Sharpe.", kept)
	case kept >= 30:
		return ufmt.Sprintf("**Verdict:** fading. Live Sharpe keeps %d%% of the backtest Sharpe.", kept)
	default:
		return "**Verdict:** likely overfit. Live results keep less than 30% of the backtest Sharpe."
	}
}

func sortedStrategies(key string) []*Strategy {
	list := make([]*Strategy, 0, strategies.Size())
	strategies.Iterate("", "", func(_ string, v any) bool {
		list = append(list, v.(*Strategy))
		return false
	})
	score := func(s *Strategy) int64 {
		st := s.stats()
		switch key {
		case "backtest":
			return st.BacktestSharpe
		case "endorsed":
			return int64(st.Endorsements)
		case "recent":
			return s.PublishedAt
		default: // live: strategies with a live record first, then by live Sharpe
			if st.LivePeriods < 2 {
				return -1_000_000 + int64(st.LivePeriods)
			}
			return st.LiveSharpe
		}
	}
	ranked := byScore{list: list, scores: make([]int64, len(list))}
	for i, s := range list {
		ranked.scores[i] = score(s)
	}
	sort.Stable(ranked)
	return ranked.list
}

// byScore sorts strategies by a precomputed score, highest first.
type byScore struct {
	list   []*Strategy
	scores []int64
}

func (b byScore) Len() int           { return len(b.list) }
func (b byScore) Less(i, j int) bool { return b.scores[i] > b.scores[j] }
func (b byScore) Swap(i, j int) {
	b.list[i], b.list[j] = b.list[j], b.list[i]
	b.scores[i], b.scores[j] = b.scores[j], b.scores[i]
}

func sortLinks(active string) string {
	keys := []string{"live", "backtest", "endorsed", "recent"}
	labels := []string{"live Sharpe", "backtest Sharpe", "endorsements", "newest"}
	parts := make([]string, 0, len(keys))
	for i, k := range keys {
		if k == active {
			parts = append(parts, "**"+labels[i]+"**")
		} else {
			parts = append(parts, "["+labels[i]+"]("+boardLink()+"?sort="+k+")")
		}
	}
	return strings.Join(parts, " · ")
}

func liveBatches(s *Strategy) string {
	var parts []string
	start := 0
	for i := 1; i <= len(s.LiveHeights); i++ {
		if i == len(s.LiveHeights) || s.LiveHeights[i] != s.LiveHeights[start] {
			parts = append(parts, ufmt.Sprintf("%d periods at block %d", i-start, s.LiveHeights[start]))
			start = i
		}
	}
	return strings.Join(parts, ", ")
}

func liveOr(st Stats, v string) string {
	if st.LivePeriods < 2 {
		return "—"
	}
	return v
}

func ddText(bp int64) string {
	if bp == 0 {
		return "0.00%"
	}
	return metrics.FormatBP(-bp)
}

func winText(bp int64) string {
	return strconv.FormatInt(bp/100, 10) + "%"
}

func boardLink() string {
	return "/" + strings.TrimPrefix(realmPath(), "gno.land/")
}

func realmPath() string {
	return runtimeRealmPath
}

func strategyLink(id string) string { return boardLink() + ":s/" + id }
func authorLink(addr string) string { return boardLink() + ":a/" + addr }

func helpLink(fn, id string) string {
	l := boardLink() + "$help&func=" + fn
	if id != "" {
		l += "&id=" + id
	}
	return l
}

func shortAddr(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "…" + a[len(a)-4:]
}

// clean keeps user text from breaking tables or injecting markdown links.
func clean(s string) string {
	r := strings.NewReplacer("|", "/", "[", "(", "]", ")", "<", "‹", ">", "›", "\n", " ", "\r", " ", "`", "'")
	return r.Replace(s)
}

func plural(n int, word string) string {
	if n == 1 {
		return "1 " + word
	}
	return strconv.Itoa(n) + " " + word + "s"
}
