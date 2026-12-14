package kimchiboard

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v2"
	"gno.land/p/nt/ufmt/v0"
)

const (
	realmLink = "/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchiboard/v2"
	pkgLink   = "/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v2"
	callLink  = "/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchicall/v2"
	sparkLen  = 36
	listLen   = 48
)

// Render draws the board. Paths: "" (overview), "asset/<SYM>",
// "round/<id>", "reporters".
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "asset/"):
		return renderAsset(strings.TrimPrefix(path, "asset/"))
	case strings.HasPrefix(path, "round/"):
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "round/"), 10, 64)
		if err != nil {
			return "# Not found\n\nRound ids are numbers.\n"
		}
		return renderRound(id)
	case path == "reporters":
		return renderReporters()
	}
	return "# Not found\n\n[Back to the board](" + realmLink + ")\n"
}

func stamp(unix int64) string {
	t := time.Unix(unix, 0).UTC()
	k := t.Add(9 * time.Hour)
	return t.Format("2006-01-02 15:04") + " UTC (" + k.Format("15:04") + " KST)"
}

func activeCount() int {
	n := 0
	reporters.Iterate("", "", func(_ string, v any) bool {
		if v.(*Reporter).Active {
			n++
		}
		return false
	})
	return n
}

// confirmedSeries returns up to max confirmed rounds, oldest first.
func confirmedSeries(max int) []*Round {
	var out []*Round
	for i := len(order) - 1; i >= 0 && len(out) < max; i-- {
		if rd, ok := loadSummary(order[i]); ok && rd.Confirmed {
			out = append(out, rd)
		}
	}
	for i, j := 0, len(out)-1; i < j; i, j = i+1, j-1 {
		out[i], out[j] = out[j], out[i]
	}
	return out
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Kimchi Board\n\n")
	b.WriteString("How much more a coin costs in Korean won on Upbit and Bithumb than abroad in dollars. ")
	b.WriteString(ufmt.Sprintf("%d reporter keys, each with its own price sources (all run by the author for now), report once per %d-minute round; this realm takes the median of each field and confirms a round once %d keys have reported in it. A confirmed round can still change until it ends.\n\n",
		activeCount(), RoundSeconds/60, quorum))

	series := confirmedSeries(sparkLen)
	if len(series) == 0 {
		b.WriteString("No confirmed round yet.\n\n")
		b.WriteString("[Reporters](" + realmLink + ":reporters)\n")
		return b.String()
	}
	rd := series[len(series)-1]
	b.WriteString(ufmt.Sprintf("**Round %d**, %d reports, last report %s. [Raw reports](%s:round/%d)\n\n",
		rd.ID, rd.NReports, stamp(rd.Updated), realmLink, rd.ID))

	b.WriteString(ufmt.Sprintf("USD/KRW rate **%s**, USDT on Upbit **%s** won. The dollar premium, USDT against the rate, is **%s**.\n\n",
		kimchi.FormatFixed(rd.FX, kimchi.FXScale, 2),
		kimchi.FormatFixed(rd.USDT, kimchi.KRWScale, 2),
		kimchi.FormatPPM(rd.USDTPPM)))
	b.WriteString("| Coin | Upbit (KRW) | Abroad (USD) | Upbit premium | coin's own part | Bithumb premium | trend |\n")
	b.WriteString("|---|--:|--:|--:|--:|--:|---|\n")
	for i, sym := range assets {
		m := rd.Med[i]
		var hist []int64
		for _, s := range series {
			hist = append(hist, s.UpbitPPM[i])
		}
		own, _ := coinPremium(rd, i, VenueUpbit)
		b.WriteString(ufmt.Sprintf("| [%s](%s:asset/%s) | %s | %s | **%s** | %s | %s | %s |\n",
			sym, realmLink, sym,
			kimchi.FormatFixed(m.Upbit, kimchi.KRWScale, krwDecimals(m.Upbit)),
			kimchi.FormatFixed(m.USD, kimchi.USDScale, usdDecimals(m.USD)),
			kimchi.FormatPPM(rd.UpbitPPM[i]),
			kimchi.FormatPPM(own),
			kimchi.FormatPPM(rd.BithumbPPM[i]),
			kimchi.Sparkline(hist)))
	}
	b.WriteString("\n")
	b.WriteString("Premium = won price / (dollar price x USD/KRW rate) - 1. The coin's own part prices the dollar at USDT on Upbit instead of the rate, so it leaves out the dollar premium. All of it is computed in integers from the round medians.\n\n")
	if c := chartSVG(series); c != "" {
		b.WriteString(c + "\n\n")
		b.WriteString(ufmt.Sprintf("Upbit premium of each coin and the dollar premium (dashed) over the last %d confirmed rounds.\n\n", len(series)))
	}

	b.WriteString("## Use it from your realm\n\n")
	b.WriteString("```go\nimport board \"gno.land" + realmLink + "\"\n\n")
	b.WriteString("ppm, round, updated, ok := board.Premium(\"BTC\", \"upbit\") // 10_000 ppm = 1%\n```\n\n")
	b.WriteString("Only confirmed rounds' prices and premiums are readable. The math lives in the pure package [kimchi](" + pkgLink + ") (median, premium, freshness, formatting). ")
	b.WriteString("[Kimchi Call](" + callLink + ") is a small game that settles on these rounds.\n\n")
	b.WriteString("[Reporters](" + realmLink + ":reporters)")
	for _, sym := range assets {
		b.WriteString(" | [" + sym + " history](" + realmLink + ":asset/" + sym + ")")
	}
	b.WriteString("\n")
	return b.String()
}

// krwDecimals shows won to the won, and to the hundredth only for prices
// under 100 won.
func krwDecimals(v int64) int {
	if v >= 100*kimchi.KRWScale {
		return 0
	}
	return 2
}

func usdDecimals(v int64) int {
	if v >= 1_000*kimchi.USDScale {
		return 2
	}
	return 4
}

func renderAsset(sym string) string {
	i := assetIndex(sym)
	if i < 0 {
		return "# Not found\n\nTracked coins: " + Assets() + "\n"
	}
	series := confirmedSeries(listLen)
	var b strings.Builder
	b.WriteString("# " + sym + " kimchi premium\n\n")
	if len(series) == 0 {
		b.WriteString("No confirmed round yet.\n")
		return b.String()
	}
	var up, bt []int64
	for _, s := range series {
		up = append(up, s.UpbitPPM[i])
		bt = append(bt, s.BithumbPPM[i])
	}
	b.WriteString("Upbit   " + kimchi.Sparkline(up) + "\n\n")
	b.WriteString("Bithumb " + kimchi.Sparkline(bt) + "\n\n")
	b.WriteString("| Round | Time | Reports | Upbit premium | Bithumb premium | USDT premium |\n|---|---|--:|--:|--:|--:|\n")
	for k := len(series) - 1; k >= 0; k-- {
		s := series[k]
		b.WriteString(ufmt.Sprintf("| [%d](%s:round/%d) | %s | %d | %s | %s | %s |\n",
			s.ID, realmLink, s.ID, stamp(s.Updated), s.NReports,
			kimchi.FormatPPM(s.UpbitPPM[i]), kimchi.FormatPPM(s.BithumbPPM[i]), kimchi.FormatPPM(s.USDTPPM)))
	}
	b.WriteString("\n[Back to the board](" + realmLink + ")\n")
	return b.String()
}

func renderRound(id int64) string {
	rd, found := loadRound(id)
	if !found {
		return "# Round not found\n\nOnly the newest " + strconv.Itoa(keepRounds) + " rounds are kept.\n\n[Back to the board](" + realmLink + ")\n"
	}
	var b strings.Builder
	state := "pending"
	if rd.Confirmed {
		state = "confirmed"
	}
	b.WriteString(ufmt.Sprintf("# Round %d\n\nStarts %s. %d reports, %s.\n\n", rd.ID, stamp(RoundTime(rd.ID)), rd.NReports, state))
	if rd.Reports == nil {
		b.WriteString(ufmt.Sprintf("Raw reports are kept for the newest %d rounds; this round keeps its medians and premiums.\n\n", RawRounds))
	} else {
		b.WriteString(ufmt.Sprintf("Every value each key sent, and the median the board uses. A star marks a value more than %s from the median; it still counts, and with three reports the median ignores it.\n\n",
			strings.TrimPrefix(kimchi.FormatPPM(FlagPPM), "+")))
	}
	// one row per field, one column per report, the median last
	b.WriteString("| Field |")
	for _, r := range rd.Reports {
		name := r.Reporter.String()
		if rv := reporters.Get(r.Reporter.String()); rv != nil {
			name = rv.(*Reporter).Name
		}
		b.WriteString(" " + name + " |")
	}
	b.WriteString(" **median** |\n|---|")
	for range rd.Reports {
		b.WriteString("--:|")
	}
	b.WriteString("--:|\n")
	row := func(label string, get func(r Report) int64, med int64, scale int64, dec func(int64) int) {
		b.WriteString("| " + label + " |")
		for _, r := range rd.Reports {
			b.WriteString(" " + cell(get(r), med, scale, dec(get(r))) + " |")
		}
		b.WriteString(" **" + kimchi.FormatFixed(med, scale, dec(med)) + "** |\n")
	}
	two := func(int64) int { return 2 }
	if rd.Reports != nil {
		b.WriteString("| observed (UTC) |")
		for _, r := range rd.Reports {
			b.WriteString(" " + time.Unix(r.ObservedAt, 0).UTC().Format("15:04:05") + " |")
		}
		b.WriteString(" |\n")
	}
	row("USD/KRW rate", func(r Report) int64 { return r.FX }, rd.FX, kimchi.FXScale, two)
	row("USDT on Upbit (KRW)", func(r Report) int64 { return r.USDT }, rd.USDT, kimchi.KRWScale, two)
	for i, sym := range assets {
		m := rd.Med[i]
		row(sym+" Upbit (KRW)", func(r Report) int64 { return r.Assets[i].Upbit }, m.Upbit, kimchi.KRWScale, krwDecimals)
		row(sym+" Bithumb (KRW)", func(r Report) int64 { return r.Assets[i].Bithumb }, m.Bithumb, kimchi.KRWScale, krwDecimals)
		row(sym+" abroad (USD)", func(r Report) int64 { return r.Assets[i].USD }, m.USD, kimchi.USDScale, usdDecimals)
	}
	if rd.Confirmed {
		b.WriteString("\n| Coin | Upbit premium | Bithumb premium |\n|---|--:|--:|\n")
		for i, sym := range assets {
			b.WriteString("| " + sym + " | " + kimchi.FormatPPM(rd.UpbitPPM[i]) + " | " + kimchi.FormatPPM(rd.BithumbPPM[i]) + " |\n")
		}
		b.WriteString("| USDT | " + kimchi.FormatPPM(rd.USDTPPM) + " | |\n")
	}
	b.WriteString("\n[Back to the board](" + realmLink + ")\n")
	return b.String()
}

func far(v, median int64) bool {
	d, ok := kimchi.DeviationPPM(v, median)
	return ok && d > FlagPPM
}

// reportStarred reports whether any value of r is far from rd's medians.
func reportStarred(r Report, rd *Round) bool {
	if far(r.FX, rd.FX) || far(r.USDT, rd.USDT) {
		return true
	}
	for i := range assets {
		o, m := r.Assets[i], rd.Med[i]
		if far(o.Upbit, m.Upbit) || far(o.Bithumb, m.Bithumb) || far(o.USD, m.USD) {
			return true
		}
	}
	return false
}

// cell formats a reported value and stars it when it is far from the median.
func cell(v, median, scale int64, dec int) string {
	s := kimchi.FormatFixed(v, scale, dec)
	if d, ok := kimchi.DeviationPPM(v, median); ok && d > FlagPPM {
		s += " *"
	}
	return s
}

func renderReporters() string {
	var b strings.Builder
	b.WriteString("# Reporters\n\n")
	b.WriteString(ufmt.Sprintf("A round is confirmed at %d reports. Each key fetches Upbit and Bithumb won prices and its own abroad price and USD/KRW source, then signs one report per round.\n\n", quorum))
	// count, over the rounds still kept, how many of each key's reports had
	// at least one value more than FlagPPM from its round's median
	kept, starred := map[string]int{}, map[string]int{}
	for _, id := range order {
		if raw.Get(roundKey(id)) == nil {
			continue // only rounds that still keep their raw reports
		}
		rd, ok := loadRound(id)
		if !ok || len(rd.Reports) < 2 {
			continue // a lone report is its own median
		}
		for _, r := range rd.Reports {
			k := r.Reporter.String()
			kept[k]++
			if reportStarred(r, rd) {
				starred[k]++
			}
		}
	}
	b.WriteString(ufmt.Sprintf("Starred = reports with a value more than %s from the round median, counted over the finished rounds that still keep their raw reports (up to the newest %d), leaving out rounds with a single report.\n\n", strings.TrimPrefix(kimchi.FormatPPM(FlagPPM), "+"), RawRounds))
	b.WriteString("| Name | Address | Sources | Reports | Starred | Last round | Active |\n|---|---|---|--:|--:|--:|---|\n")
	reporters.Iterate("", "", func(k string, v any) bool {
		r := v.(*Reporter)
		b.WriteString(ufmt.Sprintf("| %s | %s | %s | %d | %d of %d | %d | %t |\n", r.Name, r.Addr.String(), r.Sources, r.Reports, starred[k], kept[k], r.LastRound, r.Active))
		return false
	})
	b.WriteString("\n[Back to the board](" + realmLink + ")\n")
	return b.String()
}
