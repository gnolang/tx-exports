package hall

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/g10y4q0lhfkynwmnsg5vwme0558l38ez94t39epw/seerhall/score"
	"gno.land/r/sys/users"
)

// pkgPath is this realm's path (rewritten by the deploy script).
const pkgPath = "gno.land/r/g10y4q0lhfkynwmnsg5vwme0558l38ez94t39epw/seerhall/hall"

const (
	listLimit = 20  // questions per home-page section
	scanLimit = 500 // newest questions the home page looks at
)

// link returns the gnoweb URL path of a page of this realm, e.g.
// link("q/1") = "/r/<ns>/seerhall/hall:q/1".
func link(sub string) string {
	return "/" + strings.TrimPrefix(pkgPath, "gno.land/") + ":" + sub
}

// Render draws the game. Paths: "" (the tavern), "q/<id>", "p/<address>",
// "board", "questions", "rules".
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "q/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "q/"))
		if err != nil || questions.Get(qkey(id)) == nil {
			return notFound()
		}
		return renderQuestion(getQuestion(id))
	case strings.HasPrefix(path, "p/"):
		addr := address(strings.TrimPrefix(path, "p/"))
		if !addr.IsValid() {
			return notFound()
		}
		return renderPlayer(addr)
	case path == "board":
		return "# Leaderboard\n\n[← Tavern](" + link("") + ")\n\n" + renderBoard(50)
	case path == "questions":
		return renderAllQuestions()
	case path == "rules":
		return renderRules()
	}
	return notFound()
}

// notFound is shown for unknown paths, ids and addresses.
func notFound() string {
	return "# Not found\n\n[← Back to the tavern](" + link("") + ")\n"
}

// renderHome draws the tavern: how to play, open questions, questions
// being settled and the top seers. It looks at the newest scanLimit
// questions and lists at most listLimit per section.
func renderHome() string {
	var b strings.Builder
	b.WriteString("# Seerhall\n\n")
	b.WriteString("*A forecasting tavern. Predict real-world questions, level up your gnome by being right, and the best seers become the jury that decides what really happened.*\n\n")
	b.WriteString("<gno-columns>\n\n### 1. Forecast\nGive the chance (1-99%) that a question resolves YES. Change it until it closes.\n\n")
	b.WriteString("<gno-columns-sep>\n\n### 2. Level up\nHonest, accurate forecasts earn points ([rules](" + link("rules") + ")). Your gnome grows with your level.\n\n")
	b.WriteString("<gno-columns-sep>\n\n### 3. Judge\nFrom level " + strconv.Itoa(params.JuryMinLevel) + ", you sit on the jury that settles disputed outcomes and earns deposits.\n\n</gno-columns>\n\n")

	t := now()
	var open, settling []*Question
	scanned := 0
	questions.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Question)
		switch q.status(t) {
		case "open":
			if len(open) < listLimit {
				open = append(open, q)
			}
		case "closed", "awaiting report", "reported", "disputed":
			if len(settling) < listLimit {
				settling = append(settling, q)
			}
		}
		scanned++
		return scanned >= scanLimit || (len(open) >= listLimit && len(settling) >= listLimit)
	})

	b.WriteString("## Open questions\n\n")
	if len(open) == 0 {
		b.WriteString("*No open questions right now.*\n\n")
	} else {
		b.WriteString("| # | question | crowd | seers | closes |\n|---|---|---:|---:|---|\n")
		for _, q := range open {
			avg, n := q.crowd()
			crowd := "-"
			if n > 0 {
				crowd = strconv.Itoa(avg) + "%"
			}
			b.WriteString("| " + strconv.Itoa(q.ID) + " | [" + cell(q.Title) + "](" + link("q/"+strconv.Itoa(q.ID)) + ") | " +
				crowd + " | " + strconv.Itoa(n) + " | " + until(q.CloseAt, t) + " |\n")
		}
		b.WriteString("\n")
	}

	if len(settling) > 0 {
		b.WriteString("## Being settled\n\n| # | question | status |\n|---|---|---|\n")
		for _, q := range settling {
			b.WriteString("| " + strconv.Itoa(q.ID) + " | [" + cell(q.Title) + "](" + link("q/"+strconv.Itoa(q.ID)) + ") | " + statusLabel(q, t) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Top seers\n\n" + renderBoard(10))
	b.WriteString("\n[All questions](" + link("questions") + ") · [Full leaderboard](" + link("board") + ") · [How scoring works](" + link("rules") + ")\n")
	return b.String()
}

// renderAllQuestions lists the newest questions with their status.
func renderAllQuestions() string {
	var b strings.Builder
	b.WriteString("# All questions\n\n[← Tavern](" + link("") + ")\n\n| # | question | status | outcome |\n|---|---|---|---|\n")
	t := now()
	n := 0
	questions.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Question)
		b.WriteString("| " + strconv.Itoa(q.ID) + " | [" + cell(q.Title) + "](" + link("q/"+strconv.Itoa(q.ID)) + ") | " + statusLabel(q, t) + " | " + q.Final.String() + " |\n")
		n++
		return n >= 200
	})
	return b.String()
}

// renderQuestion draws a question page: the crowd bar, resolution
// criteria, details, how it was settled, the action possible right now
// (see actions) and every forecast.
func renderQuestion(q *Question) string {
	var b strings.Builder
	t := now()
	id := strconv.Itoa(q.ID)
	b.WriteString("# #" + id + ": " + sanitize.InlineText(q.Title) + "\n\n")
	b.WriteString("[← Tavern](" + link("") + ")\n\n")

	avg, n := q.crowd()
	if n > 0 {
		b.WriteString("**The crowd says " + strconv.Itoa(avg) + "% YES** (" + strconv.Itoa(n) + " seers)\n\n")
		b.WriteString(bar(avg).Render("crowd forecast "+strconv.Itoa(avg)+"%") + "\n\n")
	}

	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| status | " + statusLabel(q, t) + " |\n")
	b.WriteString("| host | " + who(q.Host) + " |\n")
	b.WriteString("| forecasting closes | " + when(q.CloseAt) + " (" + until(q.CloseAt, t) + ") |\n")
	b.WriteString("| outcome can be reported | from " + when(q.ResolveAt) + " |\n")
	b.WriteString("| deposit to report or challenge | " + gnot(q.Bond) + " |\n")
	if q.Reporter != "" {
		b.WriteString("| reported | **" + q.Reported.String() + "** by " + who(q.Reporter) + ", " + when(q.ReportedAt) + " |\n")
	}
	if q.Challenger != "" {
		b.WriteString("| challenged | **" + q.Challenged.String() + "** by " + who(q.Challenger) + ", " + when(q.ChallengedAt) + " |\n")
		var tally [4]int
		q.votes.Iterate("", "", func(_ string, v any) bool {
			tally[v.(Outcome)]++
			return false
		})
		b.WriteString("| jury votes | YES " + strconv.Itoa(tally[Yes]) + " · NO " + strconv.Itoa(tally[No]) + " · INVALID " + strconv.Itoa(tally[Invalid]) + " |\n")
	}
	if q.Final != None {
		b.WriteString("| final outcome | **" + q.Final.String() + "**: " + cell(q.Note) + " |\n")
	}
	b.WriteString("\n## How it resolves\n\n")
	if q.Details == "" {
		b.WriteString("*No details given.*\n\n")
	} else {
		b.WriteString(plainText(q.Details) + "\n\n")
	}

	b.WriteString(actions(q, t))
	if q.needsScoring() {
		b.WriteString("## Scoring\n\n" + strconv.Itoa(q.scored) + " of " + strconv.Itoa(n) +
			" forecasts are scored so far; each call scores the next " + strconv.Itoa(ScoreBatch) + ". Anyone can run it.\n\n" +
			"<gno-form exec=\"Score\">\n  <gno-input name=\"id\" type=\"number\" value=\"" + id + "\" readonly=\"true\" />\n</gno-form>\n\n")
	}

	if n > 0 {
		b.WriteString("## Forecasts\n\n| seer | forecast | points |\n|---|---:|---:|\n")
		q.forecasts.Iterate("", "", func(k string, v any) bool {
			pts := "-"
			if q.Final == Yes || q.Final == No {
				pts = signed(score.Points(v.(int), q.Final == Yes))
			}
			b.WriteString("| " + who(address(k)) + " | " + strconv.Itoa(v.(int)) + "% | " + pts + " |\n")
			return false
		})
	}
	return b.String()
}

// actions is the part of a question page that offers what can be done
// next (forecast, report, challenge, vote or finalize), as gnoweb forms
// where possible and as gnokey commands for calls that carry a deposit.
func actions(q *Question, t int64) string {
	id := strconv.Itoa(q.ID)
	var b strings.Builder
	switch q.status(t) {
	case "open":
		b.WriteString("## Make your forecast\n\n")
		b.WriteString("<gno-form exec=\"Forecast\">\n")
		b.WriteString("  <gno-input name=\"id\" type=\"number\" value=\"" + id + "\" readonly=\"true\" />\n")
		b.WriteString("  <gno-input name=\"prob\" type=\"number\" placeholder=\"chance of YES, 1-99\" description=\"Your probability (percent) that this resolves YES\" />\n")
		b.WriteString("</gno-form>\n\n")
	case "awaiting report":
		b.WriteString("## Report the outcome\n\nThe event is due. Report it with a deposit of " + gnot(q.Bond) +
			"; it is returned if nobody successfully challenges you within " + dur(q.ChallengeSecs) + ".\n\n")
		b.WriteString(depositCmd("Report", id, q.Bond))
		if t >= q.ResolveAt+q.StaleSecs {
			b.WriteString(finalizeForm(id, "Nobody reported it within "+dur(q.StaleSecs)+" of its resolve time, so anyone can annul it."))
		}
	case "reported":
		if t < q.ReportedAt+q.ChallengeSecs {
			b.WriteString("## Disagree? Challenge it\n\nOpen until " + when(q.ReportedAt+q.ChallengeSecs) + ". A challenge needs the same deposit, " +
				gnot(q.Bond) + ", and sends the question to the jury.\n\n")
			b.WriteString(depositCmd("Challenge", id, q.Bond))
		} else {
			b.WriteString(finalizeForm(id, "The challenge window is over. Anyone can settle the question."))
		}
	case "disputed":
		if t < q.ChallengedAt+q.VoteSecs {
			b.WriteString("## Jury vote\n\nOpen until " + when(q.ChallengedAt+q.VoteSecs) + " to jurors (level " +
				strconv.Itoa(params.JuryMinLevel) + "+ or elders) who did not forecast this question.\n\n")
			b.WriteString("<gno-form exec=\"Vote\">\n")
			b.WriteString("  <gno-input name=\"id\" type=\"number\" value=\"" + id + "\" readonly=\"true\" />\n")
			b.WriteString("  <gno-input name=\"outcome\" type=\"radio\" value=\"yes\" description=\"Your verdict\" />\n")
			b.WriteString("  <gno-input name=\"outcome\" type=\"radio\" value=\"no\" />\n")
			b.WriteString("  <gno-input name=\"outcome\" type=\"radio\" value=\"invalid\" />\n")
			b.WriteString("</gno-form>\n\n")
		} else {
			b.WriteString(finalizeForm(id, "The jury has voted. Anyone can settle the question."))
		}
	case "closed":
		b.WriteString("> [!NOTE]\n> Forecasting is closed. The outcome can be reported from " + when(q.ResolveAt) + ".\n\n")
	}
	return b.String()
}

// finalizeForm is a gnoweb form that calls Finalize(id), with msg above it.
func finalizeForm(id, msg string) string {
	return "## Settle it\n\n" + msg + "\n\n<gno-form exec=\"Finalize\">\n  <gno-input name=\"id\" type=\"number\" value=\"" + id +
		"\" readonly=\"true\" />\n</gno-form>\n\n"
}

// depositCmd shows the command for calls that carry a deposit (gnoweb
// forms cannot attach coins).
func depositCmd(fn, id string, bond int64) string {
	send := ""
	if bond > 0 {
		send = " -send " + strconv.FormatInt(bond, 10) + "ugnot"
	}
	return "```sh\ngnokey maketx call -pkgpath " + pkgPath + " -func " + fn + " -args " + id + " -args <yes|no|invalid>" +
		send + " -gas-fee 1000000ugnot -gas-wanted 50000000 -broadcast -chainid " + runtime.ChainID() + " -remote <rpc> <your-key>\n```\n\n"
}

// renderPlayer draws a player page: gnome, level, rating, honor and the
// last HistoryLen results. Any valid address has a page.
func renderPlayer(addr address) string {
	var b strings.Builder
	p := getPlayer(addr)
	var rating, honor int64
	var forecasts, scored int
	if p != nil {
		rating, honor, forecasts, scored = p.Rating, p.Honor, p.Forecasts, p.Scored
	}
	lvl := score.Level(rating)
	b.WriteString("# " + who(addr) + "\n\n[← Tavern](" + link("") + ")\n\n")
	b.WriteString("<gno-columns>\n\n" + score.Gnome(addr.String(), lvl).Render("gnome of "+addr.String()) + "\n\n<gno-columns-sep>\n\n")
	b.WriteString("### Level " + strconv.Itoa(lvl) + ": " + score.Title(lvl) + "\n\n")
	b.WriteString("- rating: **" + signed(rating) + "**\n")
	if lvl < score.MaxLevel {
		b.WriteString("- next level at " + strconv.FormatInt(score.LevelFloor(lvl+1), 10) + "\n")
	}
	b.WriteString("- honor: " + signed(honor) + "\n")
	b.WriteString("- forecasts: " + strconv.Itoa(forecasts) + " (" + strconv.Itoa(scored) + " scored)\n")
	if isElder(addr) {
		b.WriteString("- elder of the hall\n")
	}
	b.WriteString("\n</gno-columns>\n\n")
	if p != nil && len(p.History) > 0 {
		b.WriteString("## Recent results\n\n| question | forecast | outcome | points |\n|---|---:|---|---:|\n")
		for i := len(p.History) - 1; i >= 0; i-- {
			r := p.History[i]
			b.WriteString("| [#" + strconv.Itoa(r.QID) + "](" + link("q/"+strconv.Itoa(r.QID)) + ") | " + strconv.Itoa(r.Prob) + "% | " +
				r.Outcome.String() + " | " + signed(r.Points) + " |\n")
		}
	}
	return b.String()
}

// renderBoard draws the top limit scored players, highest rating first.
func renderBoard(limit int) string {
	var b strings.Builder
	b.WriteString("| rank | seer | level | rating | honor |\n|---:|---|---|---:|---:|\n")
	rank := 0
	board.ReverseIterate("", "", func(_ string, v any) bool {
		p := getPlayer(v.(address))
		if p.Scored == 0 {
			return false
		}
		rank++
		lvl := score.Level(p.Rating)
		b.WriteString("| " + strconv.Itoa(rank) + " | " + who(p.Addr) + " | " + strconv.Itoa(lvl) + " " + score.Title(lvl) +
			" | " + signed(p.Rating) + " | " + signed(p.Honor) + " |\n")
		return rank >= limit
	})
	if rank == 0 {
		return "*Nobody has been scored yet. The first resolved question crowns the first seers.*\n"
	}
	return b.String()
}

// renderRules explains scoring, levels and settlement, with the current
// parameters filled in.
func renderRules() string {
	return "# How Seerhall works\n\n[← Tavern](" + link("") + ")\n\n" +
		"## Scoring\n\nA forecast is your probability *p* (1-99%) that the question resolves YES. When it resolves, it is graded with the **Brier score** " +
		"B = (p − 100·o)², where o = 1 for YES and 0 for NO, and you earn\n\n**points = 2500 − B**\n\n" +
		"A 50% forecast always earns 0. A 90% forecast earns +2400 if right and −5600 if wrong. Points add up to your rating, which can go down.\n\n" +
		"This rule is *proper*: you score best, on average, by giving exactly the probability you believe. Exaggerating, hedging or copying the crowd all cost points over time.\n\n" +
		"## Levels\n\nLevel *n* starts at a rating of 2500·(n−1)²: level 2 at 2,500, level 3 at 10,000, level 4 at 22,500, level 5 at 40,000.\n\n" +
		"| level | title |\n|---|---|\n| 1 | Apprentice |\n| 2 | Hedge Seer |\n| 3 | Lantern Bearer (jury) |\n| 4 | Star Reader |\n| 5 | Oracle |\n| 6 | High Oracle |\n| 7+ | Archseer |\n\n" +
		"## Settling outcomes\n\n" +
		"1. After the event, anyone **reports** the outcome (YES, NO or INVALID) with a deposit (" + gnot(params.Bond) + ").\n" +
		"2. Anyone who disagrees can **challenge** within " + dur(params.ChallengeSecs) + " with the same deposit.\n" +
		"3. Unchallenged reports stand and the deposit is returned. Challenged ones go to the **jury** for " + dur(params.VoteSecs) + ".\n" +
		"4. Jurors are seers of level " + strconv.Itoa(params.JuryMinLevel) + "+" + nameRule() + ", or elders, who did not forecast the question and have no negative honor.\n" +
		"5. The majority decides. The losing side's deposit goes half to the winning side and half to the majority jurors; if neither side was right, the jurors take both. A tie or no votes annuls the question and refunds both.\n" +
		"6. Being on the right side earns +1 honor, the wrong side −1.\n\n" +
		"INVALID or annulled questions are not scored. Questions nobody reports within " + dur(params.StaleSecs) + " of their resolve time are annulled.\n\n" +
		"## Who asks the questions\n\nQuestions come from **hosts** (communities, DAOs, projects that need forecasts), so nobody can farm points on questions they invented. " +
		"Hosts cannot forecast on their own questions.\n"
}

// nameRule is the username requirement for the rules page, if any.
func nameRule() string {
	if params.RequireName {
		return " with a registered username"
	}
	return ""
}

// --- formatting helpers

// who links to a player page, labelled with their @username or a
// shortened address.
func who(a address) string {
	label := a.String()
	if len(label) > 14 {
		label = label[:8] + "…" + label[len(label)-4:]
	}
	if u := users.ResolveAddress(a); !u.IsDeleted() {
		label = "@" + u.Name()
	}
	return "[" + sanitize.InlineText(label) + "](" + link("p/"+a.String()) + ")"
}

// cell escapes untrusted text for a markdown table cell.
func cell(s string) string { return sanitize.TableCell(s) }

// statusLabel describes a question's phase for lists, with the deadline
// that matters.
func statusLabel(q *Question, t int64) string {
	switch s := q.status(t); s {
	case "final":
		return "final: **" + q.Final.String() + "**"
	case "annulled":
		return "annulled"
	case "reported":
		if t < q.ReportedAt+q.ChallengeSecs {
			return "reported **" + q.Reported.String() + "**, challengeable " + until(q.ReportedAt+q.ChallengeSecs, t)
		}
		return "reported **" + q.Reported.String() + "**, ready to settle"
	case "disputed":
		if t < q.ChallengedAt+q.VoteSecs {
			return "disputed, jury votes until " + when(q.ChallengedAt+q.VoteSecs)
		}
		return "disputed, ready to settle"
	default:
		return s
	}
}

// when formats a Unix time as "2006-01-02 15:04 UTC".
func when(unix int64) string { return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC") }

// until formats the time left until unix, e.g. "in 3 days".
func until(unix, t int64) string {
	d := unix - t
	if d <= 0 {
		return "closed"
	}
	return "in " + dur(d)
}

// dur formats a duration in the largest sensible unit.
func dur(secs int64) string {
	switch {
	case secs >= 2*86400:
		return strconv.FormatInt(secs/86400, 10) + " days"
	case secs >= 7200:
		return strconv.FormatInt(secs/3600, 10) + " hours"
	case secs >= 120:
		return strconv.FormatInt(secs/60, 10) + " minutes"
	}
	return strconv.FormatInt(secs, 10) + " seconds"
}

// gnot formats an ugnot amount as GNOT, e.g. 1500000 -> "1.5 GNOT".
func gnot(ugnot int64) string {
	if ugnot == 0 {
		return "none"
	}
	whole := strconv.FormatInt(ugnot/1_000_000, 10)
	frac := ugnot % 1_000_000
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	return whole + "." + strings.TrimRight(f, "0") + " GNOT"
}

// signed formats n with an explicit + for positive values.
func signed(n int64) string {
	if n > 0 {
		return "+" + strconv.FormatInt(n, 10)
	}
	return strconv.FormatInt(n, 10)
}

// bar draws the crowd's YES probability as a horizontal SVG bar.
func bar(pct int) *svg.Canvas {
	c := svg.NewCanvas(320, 22).WithViewBox(0, 0, 320, 22)
	c.Append(svg.NewRectangle(0, 0, 320, 22, "#e5e8e8"))
	c.Append(svg.NewRectangle(0, 0, 320*pct/100, 22, "#28b463"))
	c.Append(svg.NewText(6, 16, "YES "+strconv.Itoa(pct)+"%", "#1b2631"))
	return c
}

// plainText shows untrusted text as plain paragraphs: every markdown,
// link and gnoweb tag is escaped, line breaks are kept.
func plainText(s string) string {
	lines := strings.Split(sanitize.NormalizeBreaks(s), "\n")
	for i, l := range lines {
		lines[i] = sanitize.InlineText(strings.TrimSpace(l))
	}
	return strings.Join(lines, "  \n")
}
