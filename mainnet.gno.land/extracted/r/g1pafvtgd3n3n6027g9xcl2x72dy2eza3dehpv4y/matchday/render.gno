package matchday

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Render serves the gnoweb pages and the json api the frontend reads.
//
//	""               home: this week's fixtures and the top of the table
//	"week/N"         one matchweek
//	"match/ID"       one match with the crowd's picks
//	"leaderboard"    the full table
//	"player/ADDR"    one player's picks and points
//	"rules"          how scoring works
//	"api/..."        json, see api.gno
func Render(path string) string {
	path = strings.Trim(path, "/")
	if strings.HasPrefix(path, "api/") || path == "api" {
		return renderAPI(strings.TrimPrefix(strings.TrimPrefix(path, "api"), "/"))
	}
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case parts[0] == "week" && len(parts) == 2:
		return renderWeek(atoiSafe(parts[1]))
	case parts[0] == "match" && len(parts) == 2:
		return renderMatch(parts[1])
	case path == "leaderboard":
		return renderLeaderboard(0)
	case parts[0] == "player" && len(parts) == 2:
		return renderPlayer(parts[1])
	case path == "rules":
		return renderRules()
	}
	return "# not found\n\nthere is no page at `" + sanitize(path) + "`.\n\n" + link("back to matchday", "")
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# matchday picks\n\n")
	b.WriteString("a free football prediction league. pick the scoreline before kickoff: ")
	b.WriteString("**3 points** for the exact score, **1 point** for the right result. no tokens at stake.\n\n")
	b.WriteString(link("leaderboard", "leaderboard") + " · " + link("rules", "rules") + " · ")
	b.WriteString(txlink("set your name", "SetName", "") + "\n\n")
	b.WriteString(statsLine() + "\n\n")

	b.WriteString(weekSection(currentWeek))

	rows := standings()
	b.WriteString("## top of the table\n\n")
	if len(rows) == 0 {
		b.WriteString("no picks yet. be the first.\n\n")
	} else {
		b.WriteString(tableRows(rows, 5))
		b.WriteString("\n" + link("full leaderboard", "leaderboard") + "\n\n")
	}

	ws := weeks()
	if len(ws) > 1 {
		b.WriteString("## all matchweeks\n\n")
		for _, w := range ws {
			b.WriteString("- " + link(weekTitle(w), "week/"+strconv.Itoa(w)) + "\n")
		}
		b.WriteString("\n")
	}
	return b.String()
}

func renderWeek(week int) string {
	if week < 1 {
		return "# not found\n\nweeks start at 1.\n"
	}
	var b strings.Builder
	b.WriteString("# " + weekTitle(week) + "\n\n")
	b.WriteString(link("matchday picks", "") + " / " + weekTitle(week) + "\n\n")
	b.WriteString(weekSection(week))
	nav := []string{}
	if week > 1 {
		nav = append(nav, link("previous week", "week/"+strconv.Itoa(week-1)))
	}
	if weekIndex.Has(padWeek(week + 1)) {
		nav = append(nav, link("next week", "week/"+strconv.Itoa(week+1)))
	}
	if len(nav) > 0 {
		b.WriteString(strings.Join(nav, " · ") + "\n")
	}
	return b.String()
}

func weekSection(week int) string {
	var b strings.Builder
	ms := weekMatches(week)
	b.WriteString("## " + weekTitle(week) + "\n\n")
	if len(ms) == 0 {
		b.WriteString("no fixtures yet for this week.\n\n")
		return b.String()
	}
	now := time.Now().Unix()
	b.WriteString("| kickoff (utc) | match | score | crowd | |\n")
	b.WriteString("| --- | --- | --- | --- | --- |\n")
	for _, m := range ms {
		action := link("details", "match/"+idNum(m.id))
		if m.status == statusScheduled && now < m.kickoff {
			action = txlink("pick", "Pick", "matchID="+idNum(m.id)) + " · " + action
		}
		b.WriteString("| " + fmtTime(m.kickoff) + " | " + m.home + " v " + m.away + " | " +
			scoreText(m, now) + " | " + crowdText(m) + " | " + action + " |\n")
	}
	b.WriteString("\n")
	return b.String()
}

func renderMatch(id string) string {
	key := normalizeID(id)
	v := matches.Get(key)
	ok := v != nil
	if !ok {
		return "# not found\n\nthere is no match " + sanitize(id) + ".\n\n" + link("back to matchday", "")
	}
	m := viewOf(v.(*match))
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("# " + m.home + " v " + m.away + "\n\n")
	b.WriteString(link("matchday picks", "") + " / " + link(weekTitle(m.week), "week/"+strconv.Itoa(m.week)) + "\n\n")
	b.WriteString("- kickoff: " + fmtTime(m.kickoff) + "\n")
	b.WriteString("- status: " + statusText(m, now) + "\n")
	if m.status == statusFinal {
		b.WriteString("- full time: **" + strconv.Itoa(m.homeGoals) + "-" + strconv.Itoa(m.awayGoals) + "**\n")
	}
	b.WriteString("- picks: " + strconv.Itoa(m.picks) + "\n\n")
	if m.status == statusScheduled && now < m.kickoff {
		b.WriteString(txlink("make your pick", "Pick", "matchID="+idNum(m.id)) + "\n\n")
	}

	b.WriteString("## the crowd says\n\n")
	if m.picks == 0 {
		b.WriteString("nobody has picked this match yet.\n\n")
	} else {
		b.WriteString("| " + m.home + " win | draw | " + m.away + " win |\n| --- | --- | --- |\n")
		b.WriteString("| " + pct(m.homeWins, m.picks) + " | " + pct(m.draws, m.picks) + " | " + pct(m.awayWins, m.picks) + " |\n\n")
		b.WriteString("most picked scores: ")
		var tops []string
		for _, s := range topScorelines(m.id, 3) {
			tops = append(tops, "`"+s.score+"` ("+strconv.Itoa(s.count)+")")
		}
		b.WriteString(strings.Join(tops, ", ") + "\n\n")
	}

	if now >= m.kickoff || m.status != statusScheduled {
		picks := matchPicks(m.id)
		if len(picks) > 0 {
			b.WriteString("## every pick\n\n| player | pick | points |\n| --- | --- | --- |\n")
			for _, p := range picks {
				pts := "-"
				if p.scored {
					pts = strconv.Itoa(p.points)
				}
				b.WriteString("| " + playerLink(p.addr, p.name) + " | " + strconv.Itoa(p.home) + "-" +
					strconv.Itoa(p.away) + " | " + pts + " |\n")
			}
			b.WriteString("\n")
		}
	} else {
		b.WriteString("individual picks show here once the match kicks off.\n")
	}
	return b.String()
}

func renderLeaderboard(limit int) string {
	var b strings.Builder
	b.WriteString("# leaderboard\n\n")
	b.WriteString(link("matchday picks", "") + " / leaderboard\n\n")
	rows := standings()
	if len(rows) == 0 {
		b.WriteString("no picks yet.\n")
		return b.String()
	}
	b.WriteString("ties are split by exact scores. players still level share a rank.\n\n")
	b.WriteString(tableRows(rows, limit))
	return b.String()
}

func tableRows(rows []ranked, limit int) string {
	var b strings.Builder
	b.WriteString("| # | player | points | exact | right result | picks |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	for i, r := range rows {
		if limit > 0 && i >= limit {
			break
		}
		b.WriteString("| " + strconv.Itoa(r.rank) + " | " + playerLink(r.addr, r.name) + " | **" +
			strconv.Itoa(r.points) + "** | " + strconv.Itoa(r.exact) + " | " + strconv.Itoa(r.correct) +
			" | " + strconv.Itoa(r.picks) + " |\n")
	}
	return b.String()
}

func renderPlayer(addrStr string) string {
	addr := address(addrStr)
	p, ok := getPlayer(addr)
	if !ok {
		return "# player not found\n\nthis address has not made a pick yet.\n\n" + link("back to matchday", "")
	}
	var b strings.Builder
	b.WriteString("# " + displayName(p.addr, p.name) + "\n\n")
	b.WriteString(link("matchday picks", "") + " / " + link("leaderboard", "leaderboard") + "\n\n")
	b.WriteString("- rank: " + strconv.Itoa(rankOf(addr)) + " of " + strconv.Itoa(players.Size()) + "\n")
	b.WriteString("- points: **" + strconv.Itoa(p.points) + "**\n")
	b.WriteString("- exact scores: " + strconv.Itoa(p.exact) + "\n")
	b.WriteString("- right results: " + strconv.Itoa(p.correct) + "\n")
	b.WriteString("- picks: " + strconv.Itoa(p.picks.Size()) + " (" + strconv.Itoa(p.settled) + " settled)\n")
	b.WriteString("- address: `" + p.addr.String() + "`\n\n")
	b.WriteString("## picks\n\n| match | pick | result | points |\n| --- | --- | --- | --- |\n")
	now := time.Now().Unix()
	p.picks.Iterate("", "", func(id string, _ any) bool {
		mv := matches.Get(id)
		m := viewOf(mv.(*match))
		t := picksByID.Get(id)
		pv := t.(*avl.Tree).Get(p.addr.String())
		pred := pv.(*prediction)
		pts := "-"
		if pred.scored {
			pts = strconv.Itoa(pred.points)
		}
		b.WriteString("| " + link(m.home+" v "+m.away, "match/"+idNum(m.id)) + " | " +
			strconv.Itoa(pred.home) + "-" + strconv.Itoa(pred.away) + " | " + scoreText(m, now) + " | " + pts + " |\n")
		return false
	})
	return b.String()
}

func renderRules() string {
	return "# rules\n\n" + link("matchday picks", "") + " / rules\n\n" +
		"1. pick the final score of any open match. you can change it as often as you like until kickoff.\n" +
		"2. picks lock at kickoff, using the chain's block time.\n" +
		"3. after full time the admin enters the result and every pick is scored at once.\n" +
		"4. **exact score: 3 points.** right result (win, draw or loss) but wrong score: 1 point. otherwise 0.\n" +
		"5. if a match is postponed or abandoned it is voided and nobody scores from it.\n" +
		"6. the table ranks by points, then exact scores. players still level share a rank.\n" +
		"7. it is free. no tokens are staked, held or paid out by this realm. you only pay the normal network fee to send a pick.\n" +
		"8. picks are stored on chain, so anyone can read them. this page hides other people's picks until kickoff.\n\n" +
		"to pick from gnoweb, use the pick link next to a match. it opens a transaction you sign with your own wallet.\n"
}

// -- formatting helpers

func weekTitle(week int) string {
	t := "matchweek " + strconv.Itoa(week)
	if l := weekLabel(week); l != "" {
		t += ": " + l
	}
	return t
}

func statsLine() string {
	return strconv.Itoa(matches.Size()) + " matches · " + strconv.Itoa(players.Size()) + " players · " +
		strconv.Itoa(totalPicks) + " picks"
}

func scoreText(m matchView, now int64) string {
	switch m.status {
	case statusFinal:
		return "**" + strconv.Itoa(m.homeGoals) + "-" + strconv.Itoa(m.awayGoals) + "**"
	case statusVoid:
		return "void"
	}
	if now >= m.kickoff {
		return "locked"
	}
	return "open"
}

func statusText(m matchView, now int64) string {
	switch m.status {
	case statusFinal:
		return "full time"
	case statusVoid:
		return "void, no points"
	}
	if now >= m.kickoff {
		return "picks locked, waiting for the result"
	}
	return "open for picks"
}

func crowdText(m matchView) string {
	if m.picks == 0 {
		return "-"
	}
	return pct(m.homeWins, m.picks) + " / " + pct(m.draws, m.picks) + " / " + pct(m.awayWins, m.picks)
}

func pct(n, total int) string {
	if total == 0 {
		return "0%"
	}
	return strconv.Itoa((n*100+total/2)/total) + "%"
}

func fmtTime(unix int64) string {
	return strings.ToLower(time.Unix(unix, 0).UTC().Format("Mon Jan 2, 15:04"))
}

func idNum(id string) string {
	return strconv.Itoa(atoiSafe(id))
}

func webPath() string {
	return strings.TrimPrefix(realmPath, "gno.land")
}

func link(text, path string) string {
	if path == "" {
		return "[" + text + "](" + webPath() + ")"
	}
	return "[" + text + "](" + webPath() + ":" + path + ")"
}

func txlink(text, fn, args string) string {
	url := webPath() + "$help&func=" + fn
	if args != "" {
		url += "&" + args
	}
	return "[" + text + "](" + url + ")"
}

func displayName(addr address, name string) string {
	if name != "" {
		return name
	}
	s := addr.String()
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func playerLink(addr address, name string) string {
	return link(displayName(addr, name), "player/"+addr.String())
}

// sanitize keeps user-supplied paths from injecting markdown.
func sanitize(s string) string {
	var b strings.Builder
	for _, r := range s {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '/' || r == '_' || r == '-' {
			b.WriteRune(r)
		}
		if b.Len() >= 64 {
			break
		}
	}
	return b.String()
}
