package kimchiboard

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v2"
	"gno.land/p/nt/ufmt/v0"
)

const (
	realmLink = "/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchiboard/v3"
	pkgLink   = "/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v2"
	callLink  = "/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchicall/v3"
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
	b.WriteString("How much more Bitcoin, Ether, XRP and Solana cost in Korean won than abroad, split into the dollar and the coin, written on gno.land every 10 minutes by reporter keys that check each other.\n\n")

	series := confirmedSeries(sparkLen)
	if len(series) == 0 {
		b.WriteString("No confirmed round yet.\n\n")
		b.WriteString("[Reporters](" + realmLink + ":reporters)\n")
		return b.String()
	}
	rd := series[len(series)-1]
	age := time.Now().Unix() - rd.Updated
	live := age <= 2*RoundSeconds
	if !live {
		b.WriteString(ufmt.Sprintf("> [!WARNING]\n> Reports have stopped: the newest confirmed round is from %s, %d minutes ago. The numbers below are from then.\n\n", stamp(rd.Updated), age/60))
	}
	kst := time.Unix(rd.Updated, 0).UTC().Add(9 * time.Hour).Format("15:04")
	b.WriteString(heroSVG(rd, live, ufmt.Sprintf("round %d, %s KST, %d of %d reports used", rd.ID, kst, rd.NUsed, rd.NReports)) + "\n\n")

	// one card per coin
	b.WriteString("<gno-columns>\n\n")
	for i, sym := range assets {
		if i > 0 {
			b.WriteString("<gno-columns-sep>\n\n")
		}
		m := rd.Med[i]
		var hist []int64
		for _, s := range series {
			hist = append(hist, s.UpbitPPM[i])
		}
		own, _ := coinPremium(rd, i, VenueUpbit)
		b.WriteString("<gno-frame>\n\n")
		b.WriteString(ufmt.Sprintf("### [%s](%s:asset/%s)\n\n", sym, realmLink, sym))
		b.WriteString(cardSVG(rd.UpbitPPM[i], hist) + "\n\n")
		b.WriteString(ufmt.Sprintf("coin's own **%s**  \nBithumb %s\n\n", kimchi.FormatPPM(own), kimchi.FormatPPM(rd.BithumbPPM[i])))
		b.WriteString(ufmt.Sprintf("%s won, $%s\n\n",
			kimchi.FormatFixed(m.Upbit, kimchi.KRWScale, krwDecimals(m.Upbit)),
			kimchi.FormatFixed(m.USD, kimchi.USDScale, usdDecimals(m.USD))))
		b.WriteString("</gno-frame>\n\n")
	}
	b.WriteString("</gno-columns>\n\n")
	b.WriteString(ufmt.Sprintf("Round [%d](%s:round/%d), last report %s. USD/KRW %s (median of three sources), USDT on Upbit %s won. A round in progress can still change until it ends.\n\n",
		rd.ID, realmLink, rd.ID, stamp(rd.Updated),
		kimchi.FormatFixed(rd.FX, kimchi.FXScale, 2), kimchi.FormatFixed(rd.USDT, kimchi.KRWScale, 2)))

	if c := chartSVG(series); c != "" {
		b.WriteString(ufmt.Sprintf("## Last %d rounds\n\n", len(series)))
		b.WriteString(c + "\n\n")
		b.WriteString("Upbit premium of each coin, and the dollar premium (USDT against the rate) dashed. The gap between a coin's line and the dashed line is the coin's own part.\n\n")
	}
	b.WriteString("Premium = won price / (dollar price x USD/KRW rate) - 1. The coin's own part prices the dollar at USDT on Upbit instead of the rate. Everything is computed in integers from the round medians.\n\n")

	b.WriteString("## Why you can check it\n\n")
	b.WriteString("<gno-columns>\n\n<gno-frame>\n\n")
	b.WriteString(ufmt.Sprintf("### %d keys, their own sources\n\nEach key has its own dollar price, its own USD/KRW rate, and its own way of reading Upbit and Bithumb (ticker, trade list, order book). Every value each key sent is on the round page.\n\n", activeCount()))
	b.WriteString("</gno-frame>\n\n<gno-columns-sep>\n\n<gno-frame>\n\n")
	b.WriteString(ufmt.Sprintf("### Median, then bench\n\nEach field is the median. With two reports they must agree within 2%%, or the round waits for a third. A key starred %d rounds in a row is benched until it is right %d rounds in a row.\n\n", BenchAfter, BenchAfter))
	b.WriteString("</gno-frame>\n\n<gno-columns-sep>\n\n<gno-frame>\n\n")
	b.WriteString(ufmt.Sprintf("### Admin in the open\n\nAdding a key or lowering the quorum waits %d minutes in a public queue. The admin key moves in two steps. Quorum now: %d.\n\n", ChangeDelay/60, quorum))
	b.WriteString("</gno-frame>\n\n</gno-columns>\n\n")
	b.WriteString(`<gno-button href="` + realmLink + `:reporters" label="Reporters and queue" />` + "\n")
	b.WriteString(`<gno-button href="` + realmLink + `:round/` + strconv.FormatInt(rd.ID, 10) + `" label="Raw reports of this round" variant="outline" />` + "\n")
	b.WriteString(`<gno-button href="` + callLink + `" label="Play Kimchi Call" variant="outline" />` + "\n\n")

	b.WriteString("## Use it from your realm\n\n")
	b.WriteString("```go\nimport board \"gno.land" + realmLink + "\"\n\n")
	b.WriteString("// the newest confirmed round that has ended, so no later report can change it\n")
	b.WriteString("ppm, round, updated, ok := board.FinalPremium(\"BTC\", \"upbit\") // 10_000 ppm = 1%\n```\n\n")
	b.WriteString("Only confirmed rounds are readable, as plain values. The math lives in the pure package [kimchi](" + pkgLink + "). [Kimchi Call](" + callLink + ") is the first realm that reads the board.\n\n")
	for k, sym := range assets {
		if k > 0 {
			b.WriteString(" | ")
		}
		b.WriteString("[" + sym + " history](" + realmLink + ":asset/" + sym + ")")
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
	var up []int64
	for _, s := range series {
		up = append(up, s.UpbitPPM[i])
	}
	b.WriteString(ufmt.Sprintf("Newest %d confirmed rounds, Upbit premium:\n\n", len(series)))
	b.WriteString(sparkSVG(up) + "\n\n")
	b.WriteString("| Round | KST | Upbit | Bithumb | Dollar | Reports |\n|---|---|--:|--:|--:|--:|\n")
	for k := len(series) - 1; k >= 0; k-- {
		s := series[k]
		b.WriteString(ufmt.Sprintf("| [%d](%s:round/%d) | %s | **%s** | %s | %s | %d |\n",
			s.ID, realmLink, s.ID, time.Unix(s.Updated, 0).UTC().Add(9*time.Hour).Format("01-02 15:04"),
			kimchi.FormatPPM(s.UpbitPPM[i]), kimchi.FormatPPM(s.BithumbPPM[i]), kimchi.FormatPPM(s.USDTPPM), s.NReports))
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
	b.WriteString(ufmt.Sprintf("# Round %d\n\nStarts %s. %d reports, %d used, %s.\n\n", rd.ID, stamp(RoundTime(rd.ID)), rd.NReports, rd.NUsed, state))
	if rd.Reports == nil {
		b.WriteString(ufmt.Sprintf("Raw reports are kept for the newest %d rounds; this round keeps its medians and premiums.\n\n", RawRounds))
	} else {
		for _, r := range rd.Reports {
			if !r.Excluded {
				continue
			}
			name := r.Reporter.String()
			if rv := reporters.Get(name); rv != nil {
				name = rv.(*Reporter).Name
			}
			b.WriteString(ufmt.Sprintf("> [!NOTE]\n> %s is benched: its reports were starred in %d finished rounds in a row, so this report is shown but left out of the medians and the quorum.\n\n", name, BenchAfter))
		}
		b.WriteString(ufmt.Sprintf("Every value each key sent, and the median the board uses. A star marks a value more than %s from the median.\n\n",
			strings.TrimPrefix(kimchi.FormatPPM(FlagPPM), "+")))
	}
	// one row per field, one column per report, the median last
	b.WriteString("| Field |")
	for _, r := range rd.Reports {
		name := r.Reporter.String()
		if rv := reporters.Get(r.Reporter.String()); rv != nil {
			name = rv.(*Reporter).Name
		}
		if r.Excluded {
			name += " (benched, left out)"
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
	b.WriteString("| Key | Sources | Reports | Starred | State |\n|---|---|--:|--:|---|\n")
	reporters.Iterate("", "", func(k string, v any) bool {
		r := v.(*Reporter)
		state := "active"
		switch {
		case !r.Active:
			state = "removed"
		case r.Benched:
			state = "benched"
		}
		addr := r.Addr.String()
		b.WriteString(ufmt.Sprintf("| **%s** [%s..%s](/u/%s) | %s | %d | %d of %d | %s |\n", r.Name, addr[:8], addr[len(addr)-4:], addr, r.Sources, r.Reports, starred[k], kept[k], state))
		return false
	})
	b.WriteString(ufmt.Sprintf("\nA key starred in %d finished rounds in a row (rounds with three or more reports) is benched: still shown, left out of the medians, back after %d clean rounds in a row.\n", BenchAfter, BenchAfter))
	b.WriteString("\n## Admin\n\n")
	b.WriteString(ufmt.Sprintf("Admin %s. Adding a reporter or lowering the quorum waits %d minutes in this public queue; anyone can apply a change once it is due (ApplyChanges). Removing a reporter or raising the quorum applies at once.\n\n", admin.String(), ChangeDelay/60))
	if len(pending) == 0 {
		b.WriteString("Queued changes: none.\n")
	} else {
		b.WriteString("Queued changes:\n\n")
		for _, c := range pending {
			what := "quorum to " + strconv.Itoa(c.N)
			if c.Kind == "add" {
				what = "add or update reporter " + c.Name + " " + c.Addr.String() + " (" + c.Sources + ")"
			}
			b.WriteString(ufmt.Sprintf("- %d: %s, due %s\n", c.ID, what, stamp(c.Due)))
		}
	}
	b.WriteString("\n[Back to the board](" + realmLink + ")\n")
	return b.String()
}
