package kimchiboard

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v2"
	"gno.land/p/nt/ufmt/v0"
)

const (
	realmLink = "/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchiboard/v13"
	pkgLink   = "/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v2"
	callLink  = "/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchicall/v13"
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

// keyCounts returns the registered keys that count toward the medians and the benched ones.
func keyCounts() (counted, benched int) {
	reporters.Iterate("", "", func(_ string, v any) bool {
		r := v.(*Reporter)
		switch {
		case !r.Active:
		case r.Benched:
			benched++
		default:
			counted++
		}
		return false
	})
	return counted, benched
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
	b.WriteString("How much more Bitcoin, Ether, XRP and Solana cost in Korean won than abroad, split into the dollar and the coin. Reporter keys send prices every 10 minutes; this realm keeps the median and shows every input.\n\n")
	b.WriteString("업비트와 빗썸에서 비트코인, 이더리움, 리플, 솔라나가 해외보다 얼마나 비싼지, 달러 몫과 코인 몫으로 나눠 10분마다 보여 줍니다.\n\n")

	series := confirmedSeries(sparkLen)
	if len(series) == 0 {
		b.WriteString("No confirmed round yet.\n\n")
		b.WriteString("[Reporters](" + realmLink + ":reporters)\n")
		return b.String()
	}
	rd := series[len(series)-1]
	var prev *Round
	if len(series) > 1 {
		prev = series[len(series)-2]
	}
	now := time.Now().Unix()
	age := now - rd.Updated
	live := age <= 2*RoundSeconds
	if !live {
		b.WriteString(ufmt.Sprintf("> [!WARNING]\n> Reports have stopped: the newest confirmed round is from %s, %d minutes ago. The numbers below are from then.\n\n", stamp(rd.Updated), age/60))
	}
	kst := time.Unix(rd.Updated, 0).UTC().Add(9 * time.Hour).Format("15:04")
	state := ufmt.Sprintf("Round %d, %s KST\n%d of %d reports used, confirmed", rd.ID, kst, rd.NUsed, rd.NReports)
	if now < RoundTime(rd.ID+1) {
		ends := time.Unix(RoundTime(rd.ID+1), 0).UTC().Add(9 * time.Hour).Format("15:04")
		state = ufmt.Sprintf("Round %d, open until %s KST\n%d of %d reports used, confirmed so far", rd.ID, ends, rd.NUsed, rd.NReports)
	}
	if !live {
		state = ufmt.Sprintf("Stopped: newest confirmed round %d, %s KST", rd.ID, kst)
	}
	b.WriteString(headerSVG(rd, prev, live, state) + "\n\n")

	// one row per coin, USDT first: its row is the dollar premium itself
	b.WriteString("| Coin | Upbit (won) | Abroad ($) | Premium | Coin part | Bithumb premium |\n")
	b.WriteString("|---|--:|--:|--:|--:|--:|\n")
	b.WriteString(ufmt.Sprintf("| USDT | %s | 1.00 | **%s** | n/a | n/a |\n",
		kimchi.FormatFixed(rd.USDT, kimchi.KRWScale, 2), kimchi.FormatPPM(rd.USDTPPM)))
	for i, sym := range assets {
		m := rd.Med[i]
		own, _ := coinPremium(rd, i, VenueUpbit)
		b.WriteString(ufmt.Sprintf("| [%s](%s:asset/%s) | %s | %s | **%s** | %s | %s |\n",
			sym, realmLink, sym,
			kimchi.FormatFixed(m.Upbit, kimchi.KRWScale, krwDecimals(m.Upbit)),
			kimchi.FormatFixed(m.USD, kimchi.USDScale, usdDecimals(m.USD)),
			kimchi.FormatPPM(rd.UpbitPPM[i]), kimchi.FormatPPM(own), kimchi.FormatPPM(rd.BithumbPPM[i])))
	}
	b.WriteString("\nPremium is on Upbit: won price / (dollar price x USD/KRW rate) - 1. Coin part prices the dollar at USDT on Upbit instead of the rate. The two parts multiply, so (1 + dollar part) x (1 + coin part) - 1 = premium; they do not simply add up. Worked out in integers from the round medians, shown here with decimals.\n\n")

	b.WriteString("## Rounds\n\n")
	three, two, split, few, none, total := roundCounts(now, 48)
	span := "Last 48 finished rounds (8 hours)"
	if total < 48 {
		span = ufmt.Sprintf("All %d finished rounds since the first report", total)
	}
	b.WriteString(ufmt.Sprintf("%s: %d confirmed with three or more reports, %d confirmed by two agreeing reports, %d where two reports did not agree, %d with too few reports, %d with no report. [Reporters and their logs](%s:reporters)\n\n", span, three, two, split, few, none, realmLink))
	if c := chartSVG(series); c != "" {
		b.WriteString(c + "\n\n")
		b.WriteString("Upbit premium of each coin, and USDT against the rate (dashed).\n\n")
	}

	b.WriteString("## How a number gets here\n\n")
	b.WriteString("| Step | Rule |\n|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Round | %d minutes; one report per key per round |\n", RoundSeconds/60))
	counted, benched := keyCounts()
	keys := ufmt.Sprintf("%d keys counted", counted)
	if benched > 0 {
		keys += ufmt.Sprintf(" and %d benched", benched)
	}
	b.WriteString(ufmt.Sprintf("| Reporters | %s, each with its own dollar price, USD/KRW rate and route into Upbit and Bithumb ([list](%s:reporters)) |\n", keys, realmLink))
	b.WriteString(ufmt.Sprintf("| Confirmed when | %d or more reports, and with two, every value within 2%% of the midpoint and the implied premiums within 0.5 points |\n", quorum))
	b.WriteString("| Value used | median of each field across the round's reports |\n")
	b.WriteString(ufmt.Sprintf("| Outlier | a value more than 2%% from the median is starred on the [round page](%s:round/%d) |\n", realmLink, rd.ID))
	b.WriteString(ufmt.Sprintf("| Bench | a key starred %d rounds in a row is left out until it is clean %d rounds in a row |\n", BenchAfter, BenchAfter))
	b.WriteString(ufmt.Sprintf("| Admin changes | adding a key or lowering the quorum waits %d minutes in a [public queue](%s:reporters) |\n\n", ChangeDelay/60, realmLink))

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
	if now := time.Now().Unix(); now < RoundTime(rd.ID+1) {
		ends := time.Unix(RoundTime(rd.ID+1), 0).UTC().Add(9 * time.Hour).Format("15:04")
		b.WriteString("Open until " + ends + " KST: more reports can still arrive and change the medians.\n\n")
	}
	if why := waitingReason(rd); why != "" {
		b.WriteString("Not confirmed: " + why + "\n\n")
	}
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
			if isActive(r.Reporter) {
				b.WriteString(ufmt.Sprintf("> [!NOTE]\n> %s is benched: its reports were starred in %d finished rounds in a row, so this report is shown but left out of the medians and the quorum.\n\n", name, BenchAfter))
			} else {
				b.WriteString(ufmt.Sprintf("> [!NOTE]\n> %s was removed while this round was still open and unconfirmed, so its report is shown but left out of the medians and the quorum.\n\n", name))
			}
		}
		b.WriteString(ufmt.Sprintf("Every value each key sent, and the median the board uses. A star marks a value more than %s from the median.\n\n",
			strings.TrimPrefix(kimchi.FormatPPM(FlagPPM), "+")))
	}
	// one row per field, one column per report in key name order, the median last
	reps := reportsByName(rd.Reports)
	b.WriteString("| Field |")
	for _, r := range reps {
		name := r.Reporter.String()
		if rv := reporters.Get(r.Reporter.String()); rv != nil {
			name = rv.(*Reporter).Name
		}
		if r.Excluded {
			name += " (left out)"
		}
		b.WriteString(" " + name + " |")
	}
	b.WriteString(" **median** |\n|---|")
	for range reps {
		b.WriteString("--:|")
	}
	b.WriteString("--:|\n")
	row := func(label string, get func(r Report) int64, med int64, scale int64, dec func(int64) int) {
		b.WriteString("| " + label + " |")
		for _, r := range reps {
			b.WriteString(" " + cell(get(r), med, scale, dec(get(r))) + " |")
		}
		b.WriteString(" **" + kimchi.FormatFixed(med, scale, dec(med)) + "** |\n")
	}
	two := func(int64) int { return 2 }
	if rd.Reports != nil {
		b.WriteString("| observed (UTC) |")
		for _, r := range reps {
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
		b.WriteString("| USDT | " + kimchi.FormatPPM(rd.USDTPPM) + " | n/a |\n")
		// the same numbers worked out from the medians above, so a reader can check them by hand
		m := rd.Med[0]
		b.WriteString("\nFrom the medians as stored (the table above rounds them): BTC on Upbit " + exact(m.Upbit, kimchi.KRWScale) + " / (" +
			exact(m.USD, kimchi.USDScale) + " x " + exact(rd.FX, kimchi.FXScale) + ") - 1 = " + groupPPM(rd.UpbitPPM[0]) + " ppm" +
			". USDT " + exact(rd.USDT, kimchi.KRWScale) + " / " + exact(rd.FX, kimchi.FXScale) + " - 1 = " + groupPPM(rd.USDTPPM) + " ppm" +
			". The board keeps whole ppm, rounded toward zero, and shows them as percent to two decimals, rounded to the nearest.\n")
	}
	if rd.Reports != nil {
		if fields, ok := recheck(rd); ok {
			b.WriteString(ufmt.Sprintf("\nChecked as this page was drawn: the %d medians and the premiums, worked out again in the VM from the reports above that count, match the stored round.\n", fields))
		} else {
			b.WriteString("\n> [!WARNING]\n> Checked as this page was drawn: the medians worked out again from the reports above do not match the stored round.\n")
		}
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
	b.WriteString(ufmt.Sprintf("A round needs %d reports to be confirmed; with only two, they must agree (every value within 2%%, the premiums within 0.5 points). Each key fetches Upbit and Bithumb won prices and its own abroad price and USD/KRW source, then signs one report per round.\n\n", quorum))
	// count, over the rounds still kept, how many of each key's reports had
	// at least one value more than FlagPPM from its round's median
	kept, starred := map[string]int{}, map[string]int{}
	for _, id := range order {
		if raw.Get(roundKey(id)) == nil {
			continue // only rounds that still keep their raw reports
		}
		rd, ok := loadRound(id)
		if !ok || rd.NUsed < 3 {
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
	b.WriteString(ufmt.Sprintf("Starred = reports with a value more than %s from the round median, counted over the finished rounds that still keep their raw reports (up to the newest %d) and used three or more reports, the same rounds the bench is judged on.\n\n", strings.TrimPrefix(kimchi.FormatPPM(FlagPPM), "+"), RawRounds))
	b.WriteString("| Key | Reports | Last round | Starred | State |\n|---|--:|---|--:|---|\n")
	for _, r := range reportersByName() {
		k := r.Addr.String()
		state := "active"
		switch {
		case !r.Active:
			state = "removed"
		case r.Benched:
			state = "benched"
		}
		addr := r.Addr.String()
		last := "none"
		if r.LastRound > 0 {
			last = ufmt.Sprintf("%d, from %s KST", r.LastRound, time.Unix(RoundTime(r.LastRound), 0).UTC().Add(9*time.Hour).Format("15:04"))
		}
		b.WriteString(ufmt.Sprintf("| **%s** [%s..%s](/u/%s) | %d | %s | %d of %d | %s |\n", r.Name, addr[:8], addr[len(addr)-4:], addr, r.Reports, last, starred[k], kept[k], state))
	}
	b.WriteString("\n| Key | Sources and route |\n|---|---|\n")
	for _, r := range reportersByName() {
		b.WriteString("| " + r.Name + " | " + r.Sources + " |\n")
	}
	b.WriteString(ufmt.Sprintf("\nA key starred in %d finished rounds in a row (rounds with three or more reports) is benched: still shown, left out of the medians, back after %d clean rounds in a row.\n", BenchAfter, BenchAfter))
	b.WriteString("\n## Bench history\n\n")
	if len(benchLog) == 0 {
		b.WriteString("No key has been benched.\n")
	} else {
		b.WriteString("| Round | Key | What | Its BTC abroad | Median |\n|--:|---|---|--:|--:|\n")
		for k := len(benchLog) - 1; k >= 0; k-- {
			f := strings.Split(benchLog[k], "|")
			if len(f) != 5 {
				continue
			}
			name := f[1]
			if rv := reporters.Get(f[1]); rv != nil {
				name = rv.(*Reporter).Name
			}
			usd, _ := strconv.ParseInt(f[3], 10, 64)
			med, _ := strconv.ParseInt(f[4], 10, 64)
			b.WriteString(ufmt.Sprintf("| [%s](%s:round/%s) | %s | %s | %s | %s |\n", f[0], realmLink, f[0], name, f[2],
				kimchi.FormatFixed(usd, kimchi.USDScale, 2), kimchi.FormatFixed(med, kimchi.USDScale, 2)))
		}
	}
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

// waitingReason says why a round is not confirmed, or "" when it is.
func waitingReason(rd *Round) string {
	if rd.Confirmed {
		return ""
	}
	if rd.NUsed < quorum {
		return ufmt.Sprintf("%d of the %d reports needed so far", rd.NUsed, quorum)
	}
	return "the two reports disagree (a value more than 2% from their midpoint, or implied premiums more than 0.5 points apart); a third report settles it"
}

func reporterName(r Report) string {
	if rv := reporters.Get(r.Reporter.String()); rv != nil {
		return rv.(*Reporter).Name
	}
	return r.Reporter.String()
}

// reportersByName lists every reporter, removed ones too, by name.
func reportersByName() []*Reporter {
	var out []*Reporter
	reporters.Iterate("", "", func(_ string, v any) bool {
		out = append(out, v.(*Reporter))
		return false
	})
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && out[j].Name < out[j-1].Name; j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// reportsByName returns a copy of a round's reports in key name order, for display.
func reportsByName(in []Report) []Report {
	out := append([]Report(nil), in...)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && reporterName(out[j]) < reporterName(out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// exact prints a stored value with every decimal its scale holds, trailing zeros dropped,
// so the hand check on the round page uses the same numbers the board used.
func exact(v, scale int64) string {
	d := 0
	for p := scale; p > 1; p /= 10 {
		d++
	}
	s := kimchi.FormatFixed(v, scale, d)
	if strings.Contains(s, ".") {
		s = strings.TrimRight(strings.TrimRight(s, "0"), ".")
	}
	return s
}

// groupPPM prints ppm with a sign and thousands separators.
func groupPPM(ppm int64) string {
	s := kimchi.FormatFixed(ppm, 1, 0)
	if ppm > 0 {
		s = "+" + s
	}
	return s
}

// recheck works a round out again from its raw reports, the same way recompute does, on a copy, and
// compares every median and premium with the stored round. It returns how many medians it compared.
func recheck(rd *Round) (int, bool) {
	c := &Round{ID: rd.ID, Reports: rd.Reports}
	recompute(c)
	n := 2 + 3*len(assets)
	if c.FX != rd.FX || c.USDT != rd.USDT || c.USDTPPM != rd.USDTPPM || c.NUsed != rd.NUsed {
		return n, false
	}
	for i := range assets {
		if c.Med[i] != rd.Med[i] || c.UpbitPPM[i] != rd.UpbitPPM[i] || c.BithumbPPM[i] != rd.BithumbPPM[i] {
			return n, false
		}
	}
	return n, true
}
