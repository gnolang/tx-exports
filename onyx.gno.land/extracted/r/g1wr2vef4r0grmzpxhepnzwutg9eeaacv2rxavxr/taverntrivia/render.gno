package taverntrivia

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render draws the realm on gnoweb. Paths: "" (home), "q/<id>", "p/<addr>",
// "s/<id>", "bank", "proposals", "how".
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "how":
		return renderHow()
	case path == "bank":
		return renderBank()
	case path == "proposals":
		return renderProposals()
	case strings.HasPrefix(path, "q/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "q/"))
		if err != nil {
			return "# Tavern Trivia\n\nBad question id.\n"
		}
		return renderQuestion(id)
	case strings.HasPrefix(path, "p/"):
		return renderPlayer(address(strings.TrimPrefix(path, "p/")))
	case strings.HasPrefix(path, "s/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "s/"))
		if err != nil {
			return "# Tavern Trivia\n\nBad season id.\n"
		}
		return renderSeason(id)
	default:
		return "# Tavern Trivia\n\nUnknown page. Try the [home page](/r/" + realmPath() + ").\n"
	}
}

func realmPath() string {
	// Render has no realm handle; the path is informational only.
	return "g1wr2vef4r0grmzpxhepnzwutg9eeaacv2rxavxr/taverntrivia"
}

func esc(s string) string {
	return sanitize.InlineText(s)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func todayQuestion() *Question {
	v := schedule.Get(today())
	if v == nil {
		return nil
	}
	return getQuestion(v.(int))
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🍺 Tavern Trivia\n\n")
	b.WriteString("One question a day. Commit your answer with a hash, claim your points after the reveal. ")
	b.WriteString("Streaks and season pots keep the tavern honest — nobody can copy, nobody can change the answer.\n\n")
	b.WriteString(ufmt.Sprintf("**Today (UTC):** %s · **Players:** %d · **Questions in bank:** %d\n\n",
		today(), players.Size(), questions.Size()))

	q := todayQuestion()
	if q == nil {
		b.WriteString("## Today's question\n\nNo question scheduled for today yet. Check back tomorrow, or [propose one](/r/" + realmPath() + ":proposals).\n\n")
	} else {
		b.WriteString("## Today's question\n\n")
		b.WriteString(questionBlock(q))
	}

	b.WriteString("## Leaderboard (all-time)\n\n")
	b.WriteString(leaderboardTable(10))

	b.WriteString("\n## Seasons\n\n")
	b.WriteString(seasonList())

	b.WriteString("\n## Recent questions\n\n")
	b.WriteString(recentQuestions(7))

	b.WriteString("\n---\n\n[How to play](/r/" + realmPath() + ":how) · [Question bank](/r/" + realmPath() + ":bank) · [Community proposals](/r/" + realmPath() + ":proposals)\n")
	return b.String()
}

func questionBlock(q *Question) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("### Q%d — %s\n\n", q.ID, esc(q.Category)))
	b.WriteString("**" + esc(q.Text) + "**\n\n")
	for i, o := range q.Options {
		mark := ""
		if q.Revealed && i == q.CorrectIndex {
			mark = " ✅"
		}
		b.WriteString(ufmt.Sprintf("%d. %s%s\n", i, esc(o), mark))
	}
	b.WriteString("\n")
	if q.Day != "" {
		b.WriteString(ufmt.Sprintf("- Day: %s\n", q.Day))
	}
	b.WriteString(ufmt.Sprintf("- Commits: %d\n", q.CommitCount))
	if q.Revealed {
		b.WriteString(ufmt.Sprintf("- Correct claims: %d\n", q.CorrectClaim))
		b.WriteString("- Status: **revealed** — claim your points with `ClaimPoints`.\n")
	} else if q.Day == today() {
		b.WriteString("- Status: **open** — commit with `CommitAnswer` (commitment = `HashAnswer(yourIndex, yourSalt)`).\n")
	} else if q.Day != "" && q.Day < today() {
		b.WriteString("- Status: **awaiting reveal** by the curator.\n")
	} else {
		b.WriteString("- Status: scheduled.\n")
	}
	if q.Demo {
		b.WriteString("- Demo question: reveal opens today once someone commits; salts are public (see README).\n")
	}
	return b.String()
}

type boardRow struct {
	addr    address
	points  int
	streak  int
	correct int
}

func sortedPlayers() []boardRow {
	var rows []boardRow
	players.Iterate("", "", func(key string, value any) bool {
		p := value.(*Player)
		rows = append(rows, boardRow{addr: p.Addr, points: p.Points, streak: p.Streak, correct: p.Correct})
		return false
	})
	for i := 0; i < len(rows); i++ {
		for j := i + 1; j < len(rows); j++ {
			if rows[j].points > rows[i].points ||
				(rows[j].points == rows[i].points && rows[j].correct > rows[i].correct) ||
				(rows[j].points == rows[i].points && rows[j].correct == rows[i].correct &&
					rows[j].addr.String() < rows[i].addr.String()) {
				rows[i], rows[j] = rows[j], rows[i]
			}
		}
	}
	return rows
}

func leaderboardTable(limit int) string {
	rows := sortedPlayers()
	if len(rows) == 0 {
		return "No players yet. Be the first to commit an answer.\n"
	}
	var b strings.Builder
	b.WriteString("| # | Player | Points | Streak | Correct |\n|---|---|---|---|---|\n")
	n := len(rows)
	if n > limit {
		n = limit
	}
	for i := 0; i < n; i++ {
		b.WriteString(ufmt.Sprintf("| %d | [%s](/r/%s:p/%s) | %d | %d | %d |\n",
			i+1, shortAddr(rows[i].addr), realmPath(), rows[i].addr.String(),
			rows[i].points, rows[i].streak, rows[i].correct))
	}
	return b.String()
}

func seasonList() string {
	if seasons.Size() == 0 {
		return "No seasons yet. Anyone can start one with `CreateSeason` plus a GNOT pot.\n"
	}
	var b strings.Builder
	b.WriteString("| # | Season | Window (UTC) | Pot | Status |\n|---|---|---|---|---|\n")
	seasons.Iterate("", "", func(key string, value any) bool {
		s := value.(*Season)
		status := "running"
		if s.Ended {
			status = "ended"
		} else if today() > s.EndDay {
			status = "ready to end"
		}
		b.WriteString(ufmt.Sprintf("| %d | [%s](/r/%s:s/%d) | %s → %s | %d ugnot | %s |\n",
			s.ID, esc(s.Name), realmPath(), s.ID, s.StartDay, s.EndDay, s.Pot, status))
		return false
	})
	return b.String()
}

func recentQuestions(limit int) string {
	var b strings.Builder
	count := 0
	questions.ReverseIterate("", "", func(key string, value any) bool {
		q := value.(*Question)
		day := q.Day
		if day == "" {
			day = "unscheduled"
		}
		status := "open"
		if q.Revealed {
			status = "revealed"
		} else if q.Day != "" && q.Day < today() {
			status = "awaiting reveal"
		}
		b.WriteString(ufmt.Sprintf("- [Q%d](/r/%s:q/%d) (%s, %s) — %s · %d commits\n",
			q.ID, realmPath(), q.ID, day, status, esc(q.Text), q.CommitCount))
		count++
		return count >= limit
	})
	if count == 0 {
		return "No questions yet.\n"
	}
	return b.String()
}

func renderQuestion(id int) string {
	q := getQuestion(id)
	if q == nil {
		return "# Tavern Trivia\n\nQuestion not found.\n"
	}
	var b strings.Builder
	b.WriteString("# Tavern Trivia\n\n")
	b.WriteString(questionBlock(q))
	b.WriteString(ufmt.Sprintf("\n- Answer commitment (curator): `%s`\n", q.AnswerHash))
	b.WriteString(ufmt.Sprintf("- Proposed by: %s\n", shortAddr(q.Proposer)))
	b.WriteString("\n[Back home](/r/" + realmPath() + ")\n")
	return b.String()
}

func renderPlayer(addr address) string {
	p := getPlayer(addr)
	var b strings.Builder
	b.WriteString("# Tavern Trivia — player\n\n")
	b.WriteString(ufmt.Sprintf("**%s**\n\n", addr.String()))
	if p == nil {
		b.WriteString("This address has not played yet.\n")
		return b.String()
	}
	b.WriteString(ufmt.Sprintf("- Points: **%d**\n", p.Points))
	b.WriteString(ufmt.Sprintf("- Current streak: %d (best %d)\n", p.Streak, p.BestStreak))
	b.WriteString(ufmt.Sprintf("- Answered: %d · Correct: %d\n", p.Answered, p.Correct))
	if p.LastCorrectDay != "" {
		b.WriteString(ufmt.Sprintf("- Last correct day: %s\n", p.LastCorrectDay))
	}
	b.WriteString("\n[Back home](/r/" + realmPath() + ")\n")
	return b.String()
}

func renderSeason(id int) string {
	s := getSeason(id)
	if s == nil {
		return "# Tavern Trivia\n\nSeason not found.\n"
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Season %d — %s\n\n", s.ID, esc(s.Name)))
	b.WriteString(ufmt.Sprintf("- Window (UTC): %s → %s\n", s.StartDay, s.EndDay))
	b.WriteString(ufmt.Sprintf("- Pot: %d ugnot\n", s.Pot))
	b.WriteString(ufmt.Sprintf("- Creator: %s\n", shortAddr(s.Creator)))
	if s.Ended {
		b.WriteString("- Status: **ended**\n\n## Prizes\n\n")
		b.WriteString("| Player | Prize (ugnot) | Withdrawn |\n|---|---|---|\n")
		for _, pr := range s.Prizes {
			w := "no"
			if pr.Withdrawn {
				w = "yes"
			}
			b.WriteString(ufmt.Sprintf("| %s | %d | %s |\n", shortAddr(pr.Addr), pr.Amount, w))
		}
		b.WriteString("\nWinners withdraw with `WithdrawPrize`.\n")
	} else {
		b.WriteString("- Status: running\n\n## Standings\n\n")
		b.WriteString(seasonStandings(s))
	}
	b.WriteString("\n[Back home](/r/" + realmPath() + ")\n")
	return b.String()
}

func seasonStandings(s *Season) string {
	type row struct {
		addr   address
		points int
	}
	var rows []row
	prefix := pad(s.ID) + ":"
	seasonPoints.Iterate(prefix, prefix+"~", func(key string, value any) bool {
		rows = append(rows, row{addr: address(key[len(prefix):]), points: value.(int)})
		return false
	})
	if len(rows) == 0 {
		return "No points scored in this season yet.\n"
	}
	for i := 0; i < len(rows); i++ {
		for j := i + 1; j < len(rows); j++ {
			if rows[j].points > rows[i].points {
				rows[i], rows[j] = rows[j], rows[i]
			}
		}
	}
	var b strings.Builder
	b.WriteString("| # | Player | Season points |\n|---|---|---|\n")
	for i, r := range rows {
		b.WriteString(ufmt.Sprintf("| %d | %s | %d |\n", i+1, shortAddr(r.addr), r.points))
	}
	return b.String()
}

func renderBank() string {
	var b strings.Builder
	b.WriteString("# Question bank\n\n")
	if questions.Size() == 0 {
		b.WriteString("The bank is empty. The curator adds questions with `AddQuestion`; anyone can `ProposeQuestion`.\n")
		return b.String()
	}
	b.WriteString("| # | Day | Category | Question | Commits | Status |\n|---|---|---|---|---|---|\n")
	questions.Iterate("", "", func(key string, value any) bool {
		q := value.(*Question)
		day := q.Day
		if day == "" {
			day = "—"
		}
		status := "queued"
		if q.Revealed {
			status = "revealed"
		} else if q.Day == today() {
			status = "open today"
		} else if q.Day != "" && q.Day < today() {
			status = "awaiting reveal"
		} else if q.Day != "" {
			status = "scheduled"
		}
		b.WriteString(ufmt.Sprintf("| %d | %s | %s | [%s](/r/%s:q/%d) | %d | %s |\n",
			q.ID, day, esc(q.Category), esc(q.Text), realmPath(), q.ID, q.CommitCount, status))
		return false
	})
	b.WriteString("\n[Back home](/r/" + realmPath() + ")\n")
	return b.String()
}

func renderProposals() string {
	var b strings.Builder
	b.WriteString("# Community proposals\n\n")
	b.WriteString("Anyone can propose a question with `ProposeQuestion`. The curator approves it into the bank with `ApproveProposal`.\n\n")
	if proposals.Size() == 0 {
		b.WriteString("No proposals yet.\n")
		return b.String()
	}
	b.WriteString("| # | Author | Category | Question | Status |\n|---|---|---|---|---|\n")
	proposals.Iterate("", "", func(key string, value any) bool {
		p := value.(*Proposal)
		b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %s |\n",
			p.ID, shortAddr(p.Author), esc(p.Category), esc(p.Text), p.Status))
		return false
	})
	b.WriteString("\n[Back home](/r/" + realmPath() + ")\n")
	return b.String()
}

func renderHow() string {
	return `# How to play Tavern Trivia

1. **Read today's question** on the home page. Four options, one correct.
2. **Commit your answer.** Compute ` + "`HashAnswer(yourIndex, yourSalt)`" + ` (the realm exposes it as a view function; any SHA-256 tool works: hex of ` + "`\"index:salt\"`" + `), then call ` + "`CommitAnswer(qid, commitment)`" + `. Keep your salt — you need it to claim. One commit per address, and it cannot be changed or copied: every answer stays hidden until the reveal.
3. **Wait for the reveal.** The next day the curator calls ` + "`RevealAnswer`" + ` with the correct index and their salt. The realm checks it against the hash committed when the question was created, so the answer can never be swapped after seeing your commits.
4. **Claim your points** with ` + "`ClaimPoints(qid, yourIndex, yourSalt)`" + `. Correct = 100 points + streak bonus (10 per consecutive correct day, capped at 50) + 20 if you are among the first 10 correct claims.
5. **Seasons.** Points earned inside a season window count toward its standings. At the end, the pot splits 50/30/20 between the top three; winners call ` + "`WithdrawPrize`" + `.

Playing is free — commits and claims cost only gas. Use the **Actions** tab of this realm on gnoweb, or ` + "`gnokey maketx call`" + `.

Demo questions are marked as such: their salts are public (see the repo README) and the curator may reveal them the same day once someone has committed, so you can play the whole loop in one sitting.

[Back home](/r/` + realmPath() + `)
`
}
