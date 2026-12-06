package wasiat

import (
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1pt8lc7x3uqex5rftxwczr9a59x7xtmezpjrc43/faraid"
	"gno.land/p/moul/txlink/v0"
)

// Render serves "", "calc?wife=1&sons=2&...", "e/<owner address>" and "about".
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "calc" || strings.HasPrefix(path, "calc?"):
		q := ""
		if i := strings.Index(path, "?"); i >= 0 {
			q = path[i+1:]
		}
		return renderCalc(q)
	case strings.HasPrefix(path, "e/"):
		e := GetEstate(address(path[2:]))
		if e == nil {
			return "# Estate not found\n\n[back](" + home() + ")\n"
		}
		return renderEstate(e)
	case path == "about":
		return renderAbout()
	}
	return "# Not found\n\n[back](" + home() + ")\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Wasiat\n\n")
	b.WriteString("**An estate that executes itself.** Lock GNOT, name your heirs, and check in now and then. ")
	b.WriteString("If you go silent, anyone can start a claim; if you still don't answer during the grace period, ")
	b.WriteString("the estate is divided by **fara'id**, the Islamic inheritance rules, and sent straight to every heir. No lawyer, no court, no custodian.\n\n")

	active, value := 0, int64(0)
	estates.Iterate("", "", func(_ string, v any) bool {
		e := v.(*Estate)
		if e.Status == Active || e.Status == Claiming {
			active++
			value += e.Balance
		}
		return false
	})
	b.WriteString("| Open estates | GNOT protected | Estates executed |\n|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(active) + " | " + Gnot(value) + " | " + strconv.Itoa(len(executed)) + " |\n\n")

	b.WriteString("## How it works\n\n")
	b.WriteString("1. **Open** an estate and send GNOT with it: [open with a 30-day check-in](" + txlink.NewLink("Open").AddArgs("checkInDays", "30", "message", "").URL() + ")\n")
	b.WriteString("2. **Name heirs** by relation (husband, wife, son, daughter, father, mother, brother, sister): [add an heir](" + txlink.NewLink("AddHeir").URL() + ")\n")
	b.WriteString("3. Optionally leave **bequests** (wasiyyah) to people who are not heirs, at most one third: [set a bequest](" + txlink.NewLink("SetBequest").URL() + ")\n")
	b.WriteString("4. **Check in** before your period runs out: [check in](" + txlink.NewLink("CheckIn").URL() + "). Withdraw or close any time: it is your money while you live.\n")
	b.WriteString("5. If you miss it, anyone may **Claim**. A grace period (a quarter of your check-in period, 10 min to 30 days) gives you one more chance. After that, **Execute** pays everyone in one transaction.\n\n")

	b.WriteString("## Who gets what? Try the calculator\n\n")
	b.WriteString("No account needed. Each example opens the full breakdown with the reason for every share:\n\n")
	ex := []struct{ q, label string }{
		{"wife=1&sons=2&daughters=1&father=1&mother=1", "a wife, 2 sons, a daughter and both parents"},
		{"husband=1&sisters=2", "a husband and 2 sisters ('awl: the shares add up to more than the estate)"},
		{"husband=1&father=1&mother=1", "a husband and both parents (the 'Umariyyah case)"},
		{"mother=1&daughters=1", "a mother and a daughter (radd: the surplus returns)"},
		{"daughters=1&sisters=1&brothers=0", "a daughter and a sister (sister as residuary with the daughter)"},
	}
	for _, x := range ex {
		b.WriteString("- [" + x.label + "](" + home() + ":calc?" + x.q + "&gnot=1200)\n")
	}
	b.WriteString("- [start from an empty family](" + home() + ":calc?gnot=1000)\n\n")

	if len(executed) > 0 {
		b.WriteString("## Recently executed\n\n")
		n := 0
		for i := len(executed) - 1; i >= 0 && n < 5; i-- {
			e := GetEstate(executed[i])
			b.WriteString("- " + estateLink(e.Owner) + " on " + stamp(e.Executed) + ", " + strconv.Itoa(len(e.Paid)) + " payments\n")
			n++
		}
		b.WriteString("\n")
	}
	b.WriteString("---\n\nShares come from the importable package [faraid](/p/g1pt8lc7x3uqex5rftxwczr9a59x7xtmezpjrc43/faraid), so any realm can use them. ")
	b.WriteString("[What is covered and what is not](" + home() + ":about). Open your own page at `" + home() + ":e/<your address>`.\n")
	return b.String()
}

func renderCalc(q string) string {
	vals, err := url.ParseQuery(q)
	if err != nil {
		return "# Bad query\n"
	}
	num := func(k string, max int) int {
		n, _ := strconv.Atoi(vals.Get(k))
		if n < 0 {
			n = 0
		}
		if n > max {
			n = max
		}
		return n
	}
	f := faraid.Family{
		Husband:   num("husband", 1) == 1,
		Wives:     num("wife", 4) + num("wives", 4),
		Sons:      num("sons", 50) + num("son", 50),
		Daughters: num("daughters", 50) + num("daughter", 50),
		Father:    num("father", 1) == 1,
		Mother:    num("mother", 1) == 1,
		Brothers:  num("brothers", 50) + num("brother", 50),
		Sisters:   num("sisters", 50) + num("sister", 50),
	}
	if f.Wives > 4 {
		f.Wives = 4
	}
	if f.Husband {
		f.Wives = 0
	}
	gnot := int64(num("gnot", 1_000_000_000))
	var b strings.Builder
	b.WriteString("# Fara'id calculator\n\n")
	b.WriteString(adjustLinks(f, gnot) + "\n\n")
	if msg := f.Validate(); msg != "" {
		b.WriteString("Add at least one heir with the links above.\n")
		return b.String()
	}
	r := faraid.Compute(f)
	b.WriteString("**Heirs:** " + f.Describe())
	if gnot > 0 {
		b.WriteString(" · **Estate:** " + Gnot(gnot*1_000_000) + " (after debts and bequests)")
	}
	b.WriteString("\n\n| Heir | Share of the estate | Each | Why |\n|---|---|---|---|\n")
	for _, s := range r.Shares {
		each := s.Each.String()
		total := s.Total.String()
		if gnot > 0 {
			total += " = " + Gnot(s.Total.Of(gnot*1_000_000))
			each += " = " + Gnot(s.Each.Of(gnot*1_000_000))
		}
		name := s.Relation
		if s.Count > 1 {
			name = strconv.Itoa(s.Count) + " × " + s.Relation
		}
		b.WriteString("| " + name + " | " + total + " | " + each + " | " + s.Basis + " |\n")
	}
	b.WriteString("\n")
	for _, x := range r.Excluded {
		b.WriteString("- Excluded: " + x + "\n")
	}
	for _, n := range r.Notes {
		b.WriteString("- " + n + "\n")
	}
	b.WriteString("\n" + pie(r) + "\n\n[back](" + home() + ")\n")
	return b.String()
}

func adjustLinks(f faraid.Family, gnot int64) string {
	type k struct {
		key   string
		label string
		n     int
		max   int
	}
	b2i := func(x bool) int {
		if x {
			return 1
		}
		return 0
	}
	keys := []k{{"husband", "husband", b2i(f.Husband), 1}, {"wife", "wife", f.Wives, 4}, {"sons", "son", f.Sons, 50}, {"daughters", "daughter", f.Daughters, 50},
		{"father", "father", b2i(f.Father), 1}, {"mother", "mother", b2i(f.Mother), 1}, {"brothers", "brother", f.Brothers, 50}, {"sisters", "sister", f.Sisters, 50}}
	query := func(over string, val int) string {
		var parts []string
		for _, x := range keys {
			n := x.n
			if x.key == over {
				n = val
			}
			if over == "husband" && val == 1 && x.key == "wife" {
				n = 0
			}
			if over == "wife" && val > 0 && x.key == "husband" {
				n = 0
			}
			if n > 0 {
				parts = append(parts, x.key+"="+strconv.Itoa(n))
			}
		}
		if gnot > 0 {
			parts = append(parts, "gnot="+strconv.FormatInt(gnot, 10))
		}
		return home() + ":calc?" + strings.Join(parts, "&")
	}
	var out []string
	for _, x := range keys {
		s := x.label + " " + strconv.Itoa(x.n)
		if x.n < x.max {
			s += " [+](" + query(x.key, x.n+1) + ")"
		}
		if x.n > 0 {
			s += " [−](" + query(x.key, x.n-1) + ")"
		}
		out = append(out, s)
	}
	return strings.Join(out, " · ")
}

// pie draws a 24-cell bar showing each class's share.
func pie(r faraid.Result) string {
	marks := []string{"🟩", "🟦", "🟨", "🟧", "🟪", "🟥", "🟫", "⬜"}
	var bar, legend strings.Builder
	cells := 0
	for i, s := range r.Shares {
		n := int(s.Total.Of(24))
		if i == len(r.Shares)-1 {
			n = 24 - cells
		}
		cells += n
		bar.WriteString(strings.Repeat(marks[i%len(marks)], n))
		legend.WriteString(marks[i%len(marks)] + " " + s.Relation + "  ")
	}
	return bar.String() + "\n\n" + legend.String()
}

func renderEstate(e *Estate) string {
	var b strings.Builder
	b.WriteString("# Estate of " + short(e.Owner) + "\n\n")
	if e.Message != "" {
		b.WriteString("> " + e.Message + "\n\n")
	}
	b.WriteString("| Status | Balance | Check-in every | Last check-in |\n|---|---|---|---|\n")
	b.WriteString("| " + e.Status.String() + " | " + Gnot(e.Balance) + " | " + human(e.PingEvery) + " | " + stamp(e.LastPing) + " |\n\n")
	now := time.Now()
	switch e.Status {
	case Active:
		open := e.LastPing.Add(e.PingEvery)
		if now.Before(open) {
			b.WriteString("The owner is checked in. A claim can open at **" + stamp(open) + "** (in " + human(open.Sub(now).Truncate(time.Minute)) + ") if they stay silent.\n\n")
		} else {
			b.WriteString("⚠️ The owner missed their check-in (due " + stamp(open) + "). Anyone may now [start a claim](" + txlink.NewLink("Claim").AddArgs("owner", e.Owner.String()).URL() + ").\n\n")
		}
	case Claiming:
		until := e.ClaimedAt.Add(e.Grace())
		b.WriteString("⏳ Claim started " + stamp(e.ClaimedAt) + " by " + short(e.ClaimedBy) + ". ")
		if now.Before(until) {
			b.WriteString("The owner can cancel it by checking in before **" + stamp(until) + "**.\n\n")
		} else {
			b.WriteString("The grace period is over: anyone may [execute the estate](" + txlink.NewLink("Execute").AddArgs("owner", e.Owner.String()).URL() + ").\n\n")
		}
	case Executed:
		b.WriteString("✅ Executed " + stamp(e.Executed) + ".\n\n## Paid\n\n| To | As | Share | Amount |\n|---|---|---|---|\n")
		for _, p := range e.Paid {
			b.WriteString("| " + short(p.To) + " | " + p.Label + " | " + p.Share + " | " + Gnot(p.Amount) + " |\n")
		}
		b.WriteString("\n[back](" + home() + ")\n")
		return b.String()
	case Closed:
		b.WriteString("The owner closed this estate.\n\n[back](" + home() + ")\n")
		return b.String()
	}

	b.WriteString("## If divided today\n\n")
	if len(e.Heirs) == 0 && len(e.Bequests) == 0 {
		b.WriteString("No heirs named yet.\n\n")
	} else {
		b.WriteString("| To | As | Share | Amount |\n|---|---|---|---|\n")
		for _, p := range Plan(e) {
			b.WriteString("| " + short(p.To) + " | " + p.Label + " | " + p.Share + " | " + Gnot(p.Amount) + " |\n")
		}
		b.WriteString("\nHeir shares are of what remains after bequests. ")
		if len(e.Heirs) > 0 {
			f := familyOf(e)
			b.WriteString("[See the reasoning](" + home() + ":calc?" + familyQuery(f) + ")\n\n")
		} else {
			b.WriteString("\n\n")
		}
	}
	b.WriteString("## Owner actions\n\n")
	b.WriteString("[Check in](" + txlink.NewLink("CheckIn").URL() + ") · ")
	b.WriteString("[Deposit](" + txlink.NewLink("Deposit").SetSend("1000000ugnot").URL() + ") · ")
	b.WriteString("[Add heir](" + txlink.NewLink("AddHeir").URL() + ") · ")
	b.WriteString("[Set bequest](" + txlink.NewLink("SetBequest").URL() + ") · ")
	b.WriteString("[Withdraw](" + txlink.NewLink("Withdraw").URL() + ") · ")
	b.WriteString("[Close](" + txlink.NewLink("Close").URL() + ")\n\n[back](" + home() + ")\n")
	return b.String()
}

func familyQuery(f faraid.Family) string {
	var p []string
	add := func(k string, n int) {
		if n > 0 {
			p = append(p, k+"="+strconv.Itoa(n))
		}
	}
	if f.Husband {
		add("husband", 1)
	}
	add("wife", f.Wives)
	add("sons", f.Sons)
	add("daughters", f.Daughters)
	if f.Father {
		add("father", 1)
	}
	if f.Mother {
		add("mother", 1)
	}
	add("brothers", f.Brothers)
	add("sisters", f.Sisters)
	return strings.Join(p, "&")
}

func renderAbout() string {
	return `# About Wasiat

**Covered heirs:** husband, up to four wives, sons, daughters, father, mother, full brothers, full sisters.

**Covered rules:** the fixed shares of An-Nisa 4:11, 4:12 and 4:176; residuaries ('asabah bin-nafs, bil-ghair and ma'al-ghair);
exclusion of siblings by a son or the father; the two 'Umariyyah cases; 'awl (proportional reduction) and radd (return of a surplus,
to the spouse only when nobody else inherits); bequests to non-heirs capped at one third.

**Not covered:** grandparents, grandchildren, half-siblings, more distant relatives, debts and funeral costs (settle them before the
estate is divided, or keep them out of it). When these apply, ask a scholar. This is a tool, not a fatwa.

**Safety:** only the owner can withdraw, change heirs or close. A claim needs the check-in period to have passed, and the owner can
still cancel it during the grace period. Execution pays every heir in one transaction; amounts round down and the rounding dust goes
to the first heir listed.

[back](` + home() + `)
`
}

// Gnot formats an ugnot amount as GNOT.
func Gnot(u int64) string {
	whole := u / 1_000_000
	frac := u % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac, 10)
		for len(f) < 6 {
			f = "0" + f
		}
		s += "." + strings.TrimRight(f, "0")
	}
	return s + " GNOT"
}

func bpString(bp int) string {
	s := strconv.Itoa(bp / 100)
	if bp%100 != 0 {
		r := strconv.Itoa(bp % 100)
		if len(r) == 1 {
			r = "0" + r
		}
		s += "." + strings.TrimRight(r, "0")
	}
	return s + "%"
}

func human(d time.Duration) string {
	switch {
	case d >= 24*time.Hour && d%(24*time.Hour) == 0:
		return strconv.Itoa(int(d/(24*time.Hour))) + " days"
	case d >= 24*time.Hour:
		return strconv.Itoa(int(d/(24*time.Hour))) + " d " + strconv.Itoa(int((d%(24*time.Hour))/time.Hour)) + " h"
	case d >= time.Hour:
		return strconv.Itoa(int(d/time.Hour)) + " h " + strconv.Itoa(int((d%time.Hour)/time.Minute)) + " min"
	}
	return strconv.Itoa(int(d/time.Minute)) + " min"
}

func stamp(t time.Time) string { return t.UTC().Format("2006-01-02 15:04 UTC") }

func short(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func estateLink(a address) string { return "[" + short(a) + "](" + home() + ":e/" + a.String() + ")" }

func home() string { return "/r/g1pt8lc7x3uqex5rftxwczr9a59x7xtmezpjrc43/wasiat" }
