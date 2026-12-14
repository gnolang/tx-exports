package kimchiboard

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v1"
	"gno.land/p/nt/ufmt/v0"
)

const (
	realmLink = "/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchiboard/v1"
	pkgLink   = "/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v1"
	callLink  = "/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchicall/v1"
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
		if v := rounds.Get(roundKey(order[i])); v != nil && v.(*Round).Confirmed {
			out = append(out, v.(*Round))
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
	b.WriteString(ufmt.Sprintf("%d reporter keys fetch the prices on their own every %d minutes; this realm takes the median of each field and confirms a round once %d of them have reported in it.\n\n",
		activeCount(), RoundSeconds/60, quorum))

	rd, ok := confirmedRound(latestConfirmed)
	if !ok {
		b.WriteString("No confirmed round yet.\n\n")
		b.WriteString("[Reporters](" + realmLink + ":reporters)\n")
		return b.String()
	}
	b.WriteString(ufmt.Sprintf("**Round %d**, %d of %d reports, last report %s. [Raw reports](%s:round/%d)\n\n",
		rd.ID, len(rd.Reports), activeCount(), stamp(rd.Updated), realmLink, rd.ID))

	series := confirmedSeries(sparkLen)
	b.WriteString(ufmt.Sprintf("USD/KRW rate **%s**, USDT on Upbit **%s** won: the dollar itself costs **%s** more in Korea.\n\n",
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
		own, _ := CoinPremiumAt(sym, VenueUpbit, rd.ID)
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
	b.WriteString("Only confirmed rounds are readable. The math lives in the pure package [kimchi](" + pkgLink + ") (median, premium, freshness, formatting). ")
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
			s.ID, realmLink, s.ID, stamp(s.Updated), len(s.Reports),
			kimchi.FormatPPM(s.UpbitPPM[i]), kimchi.FormatPPM(s.BithumbPPM[i]), kimchi.FormatPPM(s.USDTPPM)))
	}
	b.WriteString("\n[Back to the board](" + realmLink + ")\n")
	return b.String()
}

func renderRound(id int64) string {
	v := rounds.Get(roundKey(id))
	if v == nil {
		return "# Round not found\n\nOnly the last " + strconv.Itoa(KeepRounds) + " rounds are kept.\n"
	}
	rd := v.(*Round)
	var b strings.Builder
	state := "pending"
	if rd.Confirmed {
		state = "confirmed"
	}
	b.WriteString(ufmt.Sprintf("# Round %d\n\nStarts %s. %d reports, %s.\n\n", rd.ID, stamp(RoundTime(rd.ID)), len(rd.Reports), state))
	b.WriteString(ufmt.Sprintf("Values more than %s from the round median are marked with a star. They still count; the median keeps one bad report from moving the result.\n\n", kimchi.FormatPPM(FlagPPM)))
	b.WriteString("| Reporter | Observed | Included | USD/KRW | USDT (KRW) |")
	for _, sym := range assets {
		b.WriteString(" " + sym + " Upbit | " + sym + " Bithumb | " + sym + " USD |")
	}
	b.WriteString("\n|---|---|---|--:|--:|")
	for range assets {
		b.WriteString("--:|--:|--:|")
	}
	b.WriteString("\n")
	for _, r := range rd.Reports {
		name := r.Reporter.String()
		if rv := reporters.Get(r.Reporter.String()); rv != nil {
			name = rv.(*Reporter).Name
		}
		b.WriteString(ufmt.Sprintf("| %s | %s | %s | %s | %s |", name,
			time.Unix(r.ObservedAt, 0).UTC().Format("15:04:05"),
			time.Unix(r.IncludedAt, 0).UTC().Format("15:04:05"),
			cell(r.FX, rd.FX, kimchi.FXScale, 2), cell(r.USDT, rd.USDT, kimchi.KRWScale, 2)))
		for i := range assets {
			o, m := r.Assets[i], rd.Med[i]
			b.WriteString(" " + cell(o.Upbit, m.Upbit, kimchi.KRWScale, krwDecimals(o.Upbit)) +
				" | " + cell(o.Bithumb, m.Bithumb, kimchi.KRWScale, krwDecimals(o.Bithumb)) +
				" | " + cell(o.USD, m.USD, kimchi.USDScale, usdDecimals(o.USD)) + " |")
		}
		b.WriteString("\n")
	}
	b.WriteString("| **median** | | | " + kimchi.FormatFixed(rd.FX, kimchi.FXScale, 2) + " | " + kimchi.FormatFixed(rd.USDT, kimchi.KRWScale, 2) + " |")
	for i := range assets {
		m := rd.Med[i]
		b.WriteString(" " + kimchi.FormatFixed(m.Upbit, kimchi.KRWScale, krwDecimals(m.Upbit)) +
			" | " + kimchi.FormatFixed(m.Bithumb, kimchi.KRWScale, krwDecimals(m.Bithumb)) +
			" | " + kimchi.FormatFixed(m.USD, kimchi.USDScale, usdDecimals(m.USD)) + " |")
	}
	b.WriteString("\n\nTimes are UTC.\n\n[Back to the board](" + realmLink + ")\n")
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
		v := rounds.Get(roundKey(id))
		if v == nil {
			continue
		}
		rd := v.(*Round)
		if len(rd.Reports) < 2 {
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
	b.WriteString(ufmt.Sprintf("Starred = reports with a value more than %s from the round median, counted over the rounds still kept (up to %d).\n\n", kimchi.FormatPPM(FlagPPM), KeepRounds))
	b.WriteString("| Name | Address | Sources | Reports | Starred | Last round | Active |\n|---|---|---|--:|--:|--:|---|\n")
	reporters.Iterate("", "", func(k string, v any) bool {
		r := v.(*Reporter)
		b.WriteString(ufmt.Sprintf("| %s | %s | %s | %d | %d of %d | %d | %t |\n", r.Name, r.Addr.String(), r.Sources, r.Reports, starred[k], kept[k], r.LastRound, r.Active))
		return false
	})
	b.WriteString("\n[Back to the board](" + realmLink + ")\n")
	return b.String()
}
