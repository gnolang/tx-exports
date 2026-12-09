package sealedcalls

import (
	"chain/runtime"
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

const realmPath = "/r/nym-brieffactory001/sealedcalls/v1"

// Render serves the gnoweb pages:
//
//	""             home: open questions, leaderboard, recent activity
//	"q/<id>"       one question with its sealed and revealed calls
//	"board"        full leaderboard
//	"hash?..."     commitment calculator (id, addr, p, salt)
//	"about"        rules and scoring
func Render(path string) string {
	route, query := path, ""
	if i := strings.Index(path, "?"); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	switch {
	case route == "":
		return renderHome()
	case strings.HasPrefix(route, "q/"):
		id, err := strconv.ParseUint(route[2:], 10, 64)
		if err != nil {
			return notFound()
		}
		return renderQuestion(id)
	case route == "board":
		return renderBoard(0)
	case route == "hash":
		return renderHash(query)
	case route == "about":
		return renderAbout()
	}
	return notFound()
}

func header(sub string) string {
	out := "# 🔏 Sealed Calls\n\n"
	if sub != "" {
		out += "[Home](" + realmPath + ") · [Leaderboard](" + realmPath + ":board) · [Commitment calculator](" + realmPath + ":hash) · [How it works](" + realmPath + ":about)\n\n"
	}
	return out
}

func renderHome() string {
	h := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString(header(""))
	b.WriteString("*Make a call. Seal it on-chain. Get scored when the truth comes out.*\n\n")
	b.WriteString("A commit-reveal forecasting journal: your probability stays hidden behind a salted sha256 hash until the question closes, so no one can copy you and you can't rewrite history. Calls you seal but never reveal count as the worst possible score.\n\n")
	b.WriteString("<gno-button href=\"" + realmPath + ":about\" label=\"How it works\" variant=\"outline\" /> <gno-button href=\"" + realmPath + ":board\" label=\"Leaderboard\" /> <gno-button href=\"" + realmPath + ":hash\" label=\"Seal a call\" />\n\n")

	open, closed, done := 0, 0, 0
	sealed := 0
	questions.Iterate("", "", func(_ string, v any) bool {
		q := v.(*Question)
		switch q.status(h) {
		case StatusOpen:
			open++
		case StatusClosed:
			closed++
		default:
			done++
		}
		sealed += len(q.order)
		return false
	})
	b.WriteString("| 🟢 Open questions | 🔒 Calls sealed | 👤 Forecasters | 🏁 Resolved |\n|:---:|:---:|:---:|:---:|\n")
	forecasters := 0
	stats.Iterate("", "", func(_ string, v any) bool {
		if v.(*Stats).Sealed > 0 {
			forecasters++
		}
		return false
	})
	b.WriteString("| **" + strconv.Itoa(open) + "** | **" + strconv.Itoa(sealed) + "** | **" + strconv.Itoa(forecasters) + "** | **" + strconv.Itoa(done) + "** |\n\n")
	_ = closed

	b.WriteString("## Questions\n\n")
	if questions.Size() == 0 {
		b.WriteString("_No questions yet. Ask the first one below._\n\n")
	} else {
		b.WriteString("| # | Question | Status | Calls | Crowd |\n|---|---|---|---|---|\n")
		questions.ReverseIterate("", "", func(_ string, v any) bool {
			q := v.(*Question)
			b.WriteString("| [" + u64(q.ID) + "](" + realmPath + ":q/" + u64(q.ID) + ") | [" + sanitize.TableCell(q.Text) + "](" + realmPath + ":q/" + u64(q.ID) + ") | " + statusBadge(q, h) + " | " + callsCell(q) + " | " + crowdCell(q) + " |\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## 🏆 Top forecasters\n\n")
	b.WriteString(boardTable(5))
	b.WriteString("\n[Full leaderboard →](" + realmPath + ":board)\n\n")

	if len(activity) > 0 {
		b.WriteString("## Recent activity\n\n")
		for i := len(activity) - 1; i >= 0; i-- {
			b.WriteString("- " + sanitize.InlineText(activity[i]) + "\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Ask a question\n\n")
	b.WriteString("You become its resolver (and can't forecast on it). Windows are in blocks; onyx makes a block about every 3.8 seconds, so 950 blocks ≈ 1 hour and 22800 ≈ 1 day.\n\n")
	b.WriteString("<gno-form exec=\"Ask\">\n")
	b.WriteString("<gno-input name=\"text\" placeholder=\"Will BTC close above 100k on Dec 31?\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"commitBlocks\" type=\"number\" placeholder=\"Commit window in blocks (e.g. 22800)\" value=\"22800\" />\n")
	b.WriteString("<gno-input name=\"revealBlocks\" type=\"number\" placeholder=\"Reveal window in blocks (e.g. 22800)\" value=\"22800\" />\n")
	b.WriteString("</gno-form>\n\n")
	b.WriteString("---\n\nCurrent block: " + i64(h) + " · Built by Brief Factory · [Source](" + realmPath + "$source)\n")
	return b.String()
}

func renderQuestion(id uint64) string {
	v := questions.Get(idKey(id))
	if v == nil {
		return notFound()
	}
	q := v.(*Question)
	h := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString(header("q"))
	b.WriteString("## #" + u64(q.ID) + " · " + sanitize.InlineText(q.Text) + "\n\n")
	b.WriteString("**Status:** " + statusBadge(q, h) + " · **Resolver:** " + q.Author.String() + "\n\n")
	b.WriteString("| Phase | Blocks | |\n|---|---|---|\n")
	b.WriteString("| 🔒 Seal calls | " + i64(q.CreatedAt) + " → " + i64(q.CommitUntil) + " | " + phaseNote(h, q.CreatedAt, q.CommitUntil) + " |\n")
	b.WriteString("| 🔓 Reveal calls | " + i64(q.CommitUntil+1) + " → " + i64(q.RevealUntil) + " | " + phaseNote(h, q.CommitUntil+1, q.RevealUntil) + " |\n")
	res := "pending"
	if q.Resolved {
		res = "**" + yesNo(q.Outcome) + "** at block " + i64(q.ResolvedAt)
	}
	b.WriteString("| ⚖️ Outcome | | " + res + " |\n\n")

	if q.Resolved {
		if q.Outcome {
			b.WriteString("> [!SUCCESS] Resolved YES\n> Revealed calls are scored with the Brier score: (p − outcome)². Lower is better; 0.25 is a coin flip.\n\n")
		} else {
			b.WriteString("> [!CAUTION] Resolved NO\n> Revealed calls are scored with the Brier score: (p − outcome)². Lower is better; 0.25 is a coin flip.\n\n")
		}
	}

	b.WriteString("### Calls (" + callsCell(q) + ")\n\n")
	if len(q.order) == 0 {
		b.WriteString("_No sealed calls yet._\n\n")
	} else {
		b.WriteString("| Forecaster | Sealed at | Call | Brier |\n|---|---|---|---|\n")
		for _, a := range q.order {
			f := q.forecasts.Get(a.String()).(*Forecast)
			call := "🔒 sealed `" + f.Commitment[:10] + "…`"
			if f.Revealed {
				call = "**" + strconv.Itoa(f.Prob) + "% YES** " + bar(f.Prob)
			} else if q.Finalized {
				call = "👻 never revealed"
			}
			brier := "–"
			if f.Scored {
				brier = fmtBrier(f.Brier)
			}
			b.WriteString("| " + who(a) + " | " + i64(f.CommittedAt) + " | " + call + " | " + brier + " |\n")
		}
		b.WriteString("\n")
		if c := crowdCell(q); c != "–" {
			b.WriteString("**Crowd (mean of revealed calls):** " + c + "\n\n")
		}
	}

	st := q.status(h)
	idS := u64(q.ID)
	if st == StatusOpen {
		b.WriteString("### 🔒 Seal your call\n\n")
		b.WriteString("1. Pick a probability (0–100% YES) and a secret salt (8–64 chars, no `:`). **Write them down**: you need both to reveal.\n")
		b.WriteString("2. Compute your commitment with the [calculator](" + realmPath + ":hash?id=" + idS + ") or offline: `printf 'sealedcalls:v1:" + idS + ":<your g1 address>:<p>:<salt>' | sha256sum`\n")
		b.WriteString("3. Submit it:\n\n")
		b.WriteString("<gno-form exec=\"Commit\">\n<gno-input name=\"id\" value=\"" + idS + "\" readonly=\"true\" placeholder=\"Question\" />\n<gno-input name=\"commitment\" placeholder=\"64-char sha256 commitment\" required=\"true\" />\n</gno-form>\n\n")
	}
	if st == StatusClosed || st == StatusResolved {
		if h <= q.RevealUntil {
			b.WriteString("### 🔓 Reveal your call\n\n")
			b.WriteString("<gno-form exec=\"Reveal\">\n<gno-input name=\"id\" value=\"" + idS + "\" readonly=\"true\" placeholder=\"Question\" />\n<gno-input name=\"prob\" type=\"number\" placeholder=\"Probability you sealed (0-100)\" required=\"true\" />\n<gno-input name=\"salt\" placeholder=\"Salt you sealed\" required=\"true\" />\n</gno-form>\n\n")
		}
	}
	if st == StatusClosed {
		b.WriteString("### ⚖️ Resolve (author only)\n\n")
		b.WriteString("<gno-button href=\"" + realmPath + "$help&func=Resolve&id=" + idS + "&outcome=true\" label=\"Resolve YES\" variant=\"success\" /> <gno-button href=\"" + realmPath + "$help&func=Resolve&id=" + idS + "&outcome=false\" label=\"Resolve NO\" variant=\"caution\" />\n\n")
	}
	if st == StatusResolved && h > q.RevealUntil {
		b.WriteString("### Finalize\n\nThe reveal window is over. Anyone can finalize: unrevealed calls are scored as the worst possible forecast.\n\n")
		b.WriteString("<gno-button href=\"" + realmPath + "$help&func=Finalize&id=" + idS + "\" label=\"Finalize #" + idS + "\" />\n\n")
	}
	b.WriteString("---\n\nCurrent block: " + i64(h) + "\n")
	return b.String()
}

func renderBoard(limit int) string {
	var b strings.Builder
	b.WriteString(header("board"))
	b.WriteString("## 🏆 Leaderboard\n\n")
	b.WriteString("Ranked by **edge**: the sum of (0.25 − Brier) over every scored call. A coin flip earns 0 per call, a perfect call +0.25, a confident miss −0.75. Ghosted calls (sealed, never revealed) count as −0.75.\n\n")
	b.WriteString(boardTable(limit))
	return b.String()
}

func boardTable(limit int) string {
	rows := []*Stats{}
	stats.Iterate("", "", func(_ string, v any) bool {
		s := v.(*Stats)
		if s.Sealed > 0 {
			rows = append(rows, s)
		}
		return false
	})
	if len(rows) == 0 {
		return "_No forecasters yet._\n"
	}
	// insertion sort: edge desc, then scored desc
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && better(rows[j], rows[j-1]); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if limit > 0 && len(rows) > limit {
		rows = rows[:limit]
	}
	var b strings.Builder
	b.WriteString("| Rank | Forecaster | Edge | Avg Brier | Scored | Sealed | Ghosted |\n|---|---|---|---|---|---|---|\n")
	for i, s := range rows {
		avg := "–"
		if s.Scored > 0 {
			avg = fmtBrier(s.BrierSum / int64(s.Scored))
		}
		rank := medal(i)
		if s.Scored == 0 {
			rank = "–"
		}
		b.WriteString("| " + rank + " | " + who(s.Addr) + " | " + fmtEdge(s.EdgeSum) + " | " + avg + " | " + strconv.Itoa(s.Scored) + " | " + strconv.Itoa(s.Sealed) + " | " + strconv.Itoa(s.Ghosted) + " |\n")
	}
	return b.String()
}

func better(a, b *Stats) bool {
	if (a.Scored > 0) != (b.Scored > 0) {
		return a.Scored > 0 // forecasters with a track record first
	}
	if a.EdgeSum != b.EdgeSum {
		return a.EdgeSum > b.EdgeSum
	}
	return a.Scored > b.Scored
}

func renderHash(query string) string {
	vals, _ := url.ParseQuery(query)
	var b strings.Builder
	b.WriteString(header("hash"))
	b.WriteString("## Commitment calculator\n\n")
	b.WriteString("> [!WARNING]\n> This page is computed by the gnoweb server you are using, so it sees your salt. That is fine for practice; for a call that matters, compute the hash offline:\n> `printf 'sealedcalls:v1:<id>:<g1 address>:<p>:<salt>' | sha256sum`\n\n")
	idS, addrS, pS, salt := vals.Get("id"), vals.Get("addr"), vals.Get("p"), vals.Get("salt")
	if idS != "" && addrS != "" && pS != "" && salt != "" {
		id, err1 := strconv.ParseUint(idS, 10, 64)
		p, err2 := strconv.Atoi(pS)
		addr := address(addrS)
		switch {
		case err1 != nil || err2 != nil:
			b.WriteString("> [!CAUTION]\n> id and p must be numbers.\n\n")
		case !addr.IsValid():
			b.WriteString("> [!CAUTION]\n> That is not a valid g1 address.\n\n")
		case p < 0 || p > 100:
			b.WriteString("> [!CAUTION]\n> p must be between 0 and 100.\n\n")
		case len(salt) < MinSaltLen || len(salt) > MaxSaltLen || strings.Contains(salt, ":"):
			b.WriteString("> [!CAUTION]\n> The salt must be 8–64 characters with no `:`.\n\n")
		default:
			c := HashCall(id, addr, p, salt)
			b.WriteString("Your commitment for question #" + idS + ":\n\n```\n" + c + "\n```\n\n")
			b.WriteString("<gno-button href=\"" + realmPath + "$help&func=Commit&id=" + idS + "&commitment=" + c + "\" label=\"Seal it on-chain\" />\n\n")
			b.WriteString("Keep **p = " + strconv.Itoa(p) + "** and your salt. You'll need both to reveal.\n\n")
		}
	}
	b.WriteString("Open this page with `?id=<question>&addr=<your g1 address>&p=<0-100>&salt=<secret>` appended, e.g. `" + realmPath + ":hash?id=1&addr=g1...&p=70&salt=correct-horse`.\n")
	return b.String()
}

func renderAbout() string {
	var b strings.Builder
	b.WriteString(header("about"))
	b.WriteString(`## How it works

1. **Ask.** Anyone opens a yes/no question with a commit window and a reveal window (in blocks). The asker is the resolver and can't forecast on their own question.
2. **Seal.** During the commit window, forecasters submit ` + "`sha256(\"sealedcalls:v1:<id>:<address>:<p>:<salt>\")`" + `. Your address is inside the hash, so nobody can copy your commitment, and the salt stops anyone from brute-forcing the 101 possible probabilities.
3. **Reveal.** After the commit window, you publish p and the salt. The realm re-computes the hash and only accepts an exact match.
4. **Resolve.** The asker records YES or NO. Every revealed call is scored right away; later reveals are scored when they land.
5. **Finalize.** After the reveal window, anyone can finalize. Calls that were sealed and never revealed are scored as the worst possible forecast, so selective revealing never helps.

## Scoring

The Brier score of a call is (p − o)², with p your probability and o = 1 for YES, 0 for NO.

| Call | Outcome YES | Outcome NO |
|---|---|---|
| 90% | 0.0100 | 0.8100 |
| 70% | 0.0900 | 0.4900 |
| 50% | 0.2500 | 0.2500 |

**Edge** = 0.25 − Brier, summed over your scored calls. It rewards being both right and well calibrated, and it can go negative.

## Why on-chain

A forecasting record is only worth something if it can't be edited after the fact. Here the record is a public realm: every sealed hash, reveal and score is in chain state, readable by anyone, and the rules are the source code.
`)
	return b.String()
}

// ---------------------------------------------------------------------------
// small view helpers

func statusBadge(q *Question, h int64) string {
	switch q.status(h) {
	case StatusOpen:
		return "🟢 open · " + i64(q.CommitUntil-h) + " blocks left"
	case StatusClosed:
		return "🟡 revealing"
	case StatusResolved:
		return "⚖️ " + yesNo(q.Outcome)
	}
	return "🏁 final · " + yesNo(q.Outcome)
}

func phaseNote(h, from, to int64) string {
	if h < from {
		return "starts in " + i64(from-h) + " blocks"
	}
	if h > to {
		return "done"
	}
	return "**now** · " + i64(to-h) + " blocks left"
}

func callsCell(q *Question) string {
	rev := 0
	for _, a := range q.order {
		if q.forecasts.Get(a.String()).(*Forecast).Revealed {
			rev++
		}
	}
	return strconv.Itoa(len(q.order)) + " sealed, " + strconv.Itoa(rev) + " revealed"
}

func crowdCell(q *Question) string {
	sum, n := 0, 0
	for _, a := range q.order {
		f := q.forecasts.Get(a.String()).(*Forecast)
		if f.Revealed {
			sum += f.Prob
			n++
		}
	}
	if n == 0 {
		return "–"
	}
	return strconv.Itoa(sum/n) + "% YES"
}

func bar(p int) string {
	n := (p + 5) / 10
	return strings.Repeat("▰", n) + strings.Repeat("▱", 10-n)
}

func fmtBrier(bp int64) string {
	s := i64(bp)
	for len(s) < 4 {
		s = "0" + s
	}
	if len(s) > 4 {
		return s[:len(s)-4] + "." + s[len(s)-4:]
	}
	return "0." + s
}

func fmtEdge(bp int64) string {
	if bp < 0 {
		return "−" + fmtBrier(-bp)
	}
	return "+" + fmtBrier(bp)
}

func medal(i int) string {
	switch i {
	case 0:
		return "🥇"
	case 1:
		return "🥈"
	case 2:
		return "🥉"
	}
	return strconv.Itoa(i + 1)
}

func notFound() string {
	return header("404") + "## Not found\n\nThat page doesn't exist. [Back home](" + realmPath + ")\n"
}


// who renders a short, clickable address.
func who(a address) string {
	return "[" + short(a) + "](/u/" + a.String() + ")"
}
