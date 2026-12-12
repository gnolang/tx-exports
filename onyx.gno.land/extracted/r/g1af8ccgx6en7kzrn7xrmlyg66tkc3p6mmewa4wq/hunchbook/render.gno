package hunchbook

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1af8ccgx6en7kzrn7xrmlyg66tkc3p6mmewa4wq/brier"
	"gno.land/p/nt/ufmt/v0"
)

const (
	listLen   = 15 // rows per list on the home page
	boardLen  = 10 // forecasters on the leaderboard
	boardMinN = 3  // scored forecasts needed to appear on it
)

var webPath string // e.g. /r/g1.../hunchbook

func init(cur realm) {
	webPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// Render serves the gnoweb pages:
//
//	""            open questions, recent results and the leaderboard
//	"q/<id>"      one question with every forecast
//	"u/<addr>"    one forecaster's record and calibration table
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "q/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "q/"))
		if err != nil {
			return "# Not found\n\nQuestion ids are numbers."
		}
		v := questions.Get(key(id))
		if v == nil {
			return ufmt.Sprintf("# Not found\n\nThere is no question %d.", id)
		}
		return renderQuestion(v.(*Question))
	case strings.HasPrefix(path, "u/"):
		a := address(strings.TrimPrefix(path, "u/"))
		if !a.IsValid() {
			return "# Not found\n\nThat is not a valid address."
		}
		return renderUser(a)
	}
	return "# Not found"
}

func renderHome() string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("# Hunchbook\n\n")
	b.WriteString("A public scorebook for yes/no forecasts. Ask a question, put a probability on other people's questions, and let the Brier score keep track of who was right, and how sure they were. Nothing is staked; the record is the point.\n\n")
	b.WriteString("**How to take part** (with gnokey):\n\n")
	b.WriteString("- Ask: `gnokey maketx call -pkgpath gno.land" + webPath + " -func Ask -args \"<question>\" -args <minutes until it closes> ...`\n")
	b.WriteString("- Forecast: `-func Forecast -args <id> -args <1 to 99>` (change it as often as you like before the close; the last one counts)\n")
	b.WriteString("- Resolve, as the asker, after the close: `-func Resolve -args <id> -args yes|no -args \"<source>\"`\n\n")
	b.WriteString("Scores are in basis points: 0 is perfect, 2500 is a coin flip, 10000 is certain and wrong. Lower is better.\n\n")

	var open, pending, done []*Question
	questions.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Question)
		switch {
		case q.Status == StatusOpen && now < q.Closes:
			if len(open) < listLen {
				open = append(open, q)
			}
		case q.Status == StatusOpen:
			if len(pending) < listLen {
				pending = append(pending, q)
			}
		default:
			if len(done) < listLen {
				done = append(done, q)
			}
		}
		return len(open) >= listLen && len(pending) >= listLen && len(done) >= listLen
	})

	b.WriteString("## Open for forecasts\n\n")
	if len(open) == 0 {
		b.WriteString("No open questions right now.\n\n")
	} else {
		b.WriteString("| # | Question | Closes (UTC) | Forecasters | Crowd |\n|---|---|---|---|---|\n")
		for _, q := range open {
			b.WriteString(ufmt.Sprintf("| %d | %s | %s | %d | %s |\n", q.ID, qlink(q), fmtTime(q.Closes), len(q.order), fmtPct(q.crowd())))
		}
		b.WriteString("\n")
	}
	if len(pending) > 0 {
		b.WriteString("## Closed, waiting for the asker\n\n| # | Question | Closed (UTC) | Forecasters |\n|---|---|---|---|\n")
		for _, q := range pending {
			b.WriteString(ufmt.Sprintf("| %d | %s | %s | %d |\n", q.ID, qlink(q), fmtTime(q.Closes), len(q.order)))
		}
		b.WriteString("\n")
	}
	b.WriteString("## Recent results\n\n")
	if len(done) == 0 {
		b.WriteString("Nothing resolved yet.\n\n")
	} else {
		b.WriteString("| # | Question | Result | Crowd said |\n|---|---|---|---|\n")
		for _, q := range done {
			res := "voided"
			if q.Status == StatusResolved {
				res = "**" + strings.ToUpper(yesNo(q.Yes)) + "**"
			}
			b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s |\n", q.ID, qlink(q), res, fmtPct(q.crowd())))
		}
		b.WriteString("\n")
	}

	b.WriteString(ufmt.Sprintf("## Leaderboard\n\nLowest mean Brier score, among forecasters with at least %d scored forecasts.\n\n", boardMinN))
	board := leaderboard()
	if len(board) == 0 {
		b.WriteString("Nobody has enough scored forecasts yet.\n")
	} else {
		b.WriteString("| Rank | Forecaster | Scored | Mean score | Skill vs coin flip |\n|---|---|---|---|---|\n")
		for i, p := range board {
			b.WriteString(ufmt.Sprintf("| %d | %s | %d | %d | %s |\n", i+1, ulink(p.Addr), p.Record.N, p.Record.Mean(), fmtSkill(p.Record.Skill())))
		}
	}
	return b.String()
}

func renderQuestion(q *Question) string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Question %d\n\n## %s\n\n", q.ID, esc(q.Title)))
	b.WriteString(ufmt.Sprintf("- Asked by %s on %s\n", ulink(q.Asker), fmtTime(q.Created)))
	switch {
	case q.Status == StatusResolved:
		b.WriteString(ufmt.Sprintf("- Closed %s\n- **Resolved %s** on %s\n- Source: %s\n", fmtTime(q.Closes), strings.ToUpper(yesNo(q.Yes)), fmtTime(q.Settled), esc(q.Source)))
	case q.Status == StatusVoided:
		b.WriteString(ufmt.Sprintf("- Closed %s\n- **Voided** on %s, nothing scored\n- Reason: %s\n", fmtTime(q.Closes), fmtTime(q.Settled), esc(q.Source)))
	case now < q.Closes:
		b.WriteString(ufmt.Sprintf("- **Open**, closes %s\n", fmtTime(q.Closes)))
	default:
		b.WriteString(ufmt.Sprintf("- Closed %s, **waiting for the asker to resolve it**\n", fmtTime(q.Closes)))
		if now >= q.Closes+abandonSecs {
			b.WriteString("- Unresolved for 30 days: anyone can now call Void\n")
		}
	}
	b.WriteString(ufmt.Sprintf("- Crowd average: %s from %d forecaster(s)\n\n", fmtPct(q.crowd()), len(q.order)))

	if q.Status == StatusOpen && now < q.Closes {
		b.WriteString(ufmt.Sprintf("Forecast: `gnokey maketx call -pkgpath gno.land%s -func Forecast -args %d -args <1 to 99> ...`\n\n", webPath, q.ID))
	}
	if len(q.order) == 0 {
		b.WriteString("No forecasts.\n")
		return b.String()
	}
	if q.Status == StatusResolved {
		b.WriteString("| Forecaster | Forecast | Changes | Score |\n|---|---|---|---|\n")
	} else {
		b.WriteString("| Forecaster | Forecast | Changes | Last change (UTC) |\n|---|---|---|---|\n")
	}
	for _, a := range q.order {
		f := q.byAddr.Get(a.String()).(*Entry)
		last := fmtTime(f.At)
		if q.Status == StatusResolved {
			last = strconv.Itoa(f.Score)
		}
		b.WriteString(ufmt.Sprintf("| %s | %d%% | %d | %s |\n", ulink(a), f.Pct, f.Changes, last))
	}
	return b.String()
}

func renderUser(a address) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Forecaster %s\n\n", short(a)))
	b.WriteString(ufmt.Sprintf("Address: `%s`\n\n", a.String()))
	v := profiles.Get(a.String())
	if v == nil {
		b.WriteString("No questions or forecasts yet.\n")
		return b.String()
	}
	p := v.(*Profile)
	r := p.Record
	if r.N == 0 {
		b.WriteString("No scored forecasts yet.\n\n")
	} else {
		b.WriteString(ufmt.Sprintf("- Scored forecasts: %d\n- Mean Brier score: %d (coin flip: %d)\n- Skill vs coin flip: %s\n\n", r.N, r.Mean(), brier.Coinflip, fmtSkill(r.Skill())))
		b.WriteString("## Calibration\n\nWhen this forecaster said X%, how often was the answer yes?\n\n| Said | Forecasts | Average forecast | Came true |\n|---|---|---|---|\n")
		for i := 0; i < brier.Buckets; i++ {
			bk := r.Buckets[i]
			if bk.N == 0 {
				continue
			}
			b.WriteString(ufmt.Sprintf("| %d to %d%% | %d | %d%% | %d%% |\n", i*10, i*10+9, bk.N, bk.AvgPct(), bk.YesPct()))
		}
		b.WriteString("\n")
	}
	if len(p.Joined) > 0 {
		b.WriteString("## Forecasts\n\n| # | Question | Forecast | Result | Score |\n|---|---|---|---|---|\n")
		for i := len(p.Joined) - 1; i >= 0; i-- {
			q := mustGet(p.Joined[i])
			f := q.byAddr.Get(a.String()).(*Entry)
			res, score := "open", "-"
			switch q.Status {
			case StatusResolved:
				res, score = yesNo(q.Yes), strconv.Itoa(f.Score)
			case StatusVoided:
				res = "voided"
			}
			b.WriteString(ufmt.Sprintf("| %d | %s | %d%% | %s | %s |\n", q.ID, qlink(q), f.Pct, res, score))
		}
		b.WriteString("\n")
	}
	if len(p.Asked) > 0 {
		b.WriteString("## Questions asked\n\n")
		for i := len(p.Asked) - 1; i >= 0; i-- {
			q := mustGet(p.Asked[i])
			b.WriteString(ufmt.Sprintf("- %s (%s)\n", qlink(q), q.Status))
		}
	}
	return b.String()
}

// leaderboard returns the best forecasters by mean score, ties broken by
// more scored forecasts, then by address so the order is stable.
func leaderboard() []*Profile {
	var out []*Profile
	profiles.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Profile)
		if p.Record.N >= boardMinN {
			out = append(out, p)
		}
		return false
	})
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && better(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	if len(out) > boardLen {
		out = out[:boardLen]
	}
	return out
}

func better(a, b *Profile) bool {
	// compare means exactly: a.Sum/a.N < b.Sum/b.N
	l, r := a.Record.Sum*b.Record.N, b.Record.Sum*a.Record.N
	if l != r {
		return l < r
	}
	if a.Record.N != b.Record.N {
		return a.Record.N > b.Record.N
	}
	return a.Addr.String() < b.Addr.String()
}

func qlink(q *Question) string {
	return ufmt.Sprintf("[%s](%s:q/%d)", esc(q.Title), webPath, q.ID)
}

func ulink(a address) string {
	return ufmt.Sprintf("[%s](%s:u/%s)", short(a), webPath, a.String())
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func fmtTime(t int64) string {
	return time.Unix(t, 0).UTC().Format("2006-01-02 15:04")
}

func fmtPct(p int) string {
	if p < 0 {
		return "-"
	}
	return strconv.Itoa(p) + "%"
}

func fmtSkill(s int) string {
	if s > 0 {
		return "+" + strconv.Itoa(s) + "%"
	}
	return strconv.Itoa(s) + "%"
}

// esc makes user text safe to drop into markdown: no links, emphasis,
// headings, tables or raw HTML can be injected.
func esc(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '[', ']', '(', ')', '#', '|', '<', '>', '!', '~':
			b.WriteRune('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}
