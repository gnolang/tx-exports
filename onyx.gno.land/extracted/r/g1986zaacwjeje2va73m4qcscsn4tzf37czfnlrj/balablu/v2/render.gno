package balablu

// Render draws every page of the realm in gnoweb (gno.land's web viewer).
// The full BalaBlu web app reads the same data from Render("api/…").

import (
	"strconv"
	"strings"
	"time"
)

// Base is this realm's web path. deploy.sh swaps in the real one.
const Base = "/r/g1986zaacwjeje2va73m4qcscsn4tzf37czfnlrj/balablu/v2"

func itoa(n int64) string { return strconv.FormatInt(n, 10) }
func pct(bp int64) string { return strconv.FormatInt(bp/100, 10) + "%" }

// bar draws the odds as text: ███████░░░
func bar(bp int64) string {
	n := int((bp + 500) / 1000)
	if n > 10 {
		n = 10
	}
	return strings.Repeat("█", n) + strings.Repeat("░", 10-n)
}

func statusText(c *Claim) string {
	switch c.Status {
	case StatusFact:
		return "✅ settled: FACT"
	case StatusBalablu:
		return "🙅 settled: BALABLU"
	case StatusVoid:
		return "⚪ withdrawn"
	case StatusChallenged:
		return "⚖️ ruling: " + statusName(c.Ruling.Proposed) + " proposed"
	case StatusEscalated:
		return "🏛️ with the council"
	}
	if c.Settles != 0 {
		return "🔮 settles " + time.Unix(c.Settles, 0).UTC().Format("2 Jan 2006")
	}
	return "🟢 open"
}

func short(a address) string {
	s := string(a)
	if strings.HasPrefix(s, "guest:") {
		return "guest " + s[6:12]
	}
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func claimLink(id int) string { return Base + ":claim/" + strconv.Itoa(id) }

func notFound() string { return "# Not found\n\n[Back home](" + Base + ")" }

// Render is called by gnoweb for every page of this realm.
func Render(path string) string {
	switch {
	case strings.HasPrefix(path, "api/"):
		return renderAPI(strings.TrimPrefix(path, "api/"))
	case path == "":
		return renderHome()
	case path == "how":
		return renderHow()
	case path == "leaderboard":
		return renderLeaderboard()
	case path == "council":
		return renderCouncil()
	case path == "rulings":
		return renderRulings()
	case strings.HasPrefix(path, "claim/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "claim/"))
		if err != nil {
			return notFound()
		}
		return renderClaim(id)
	case strings.HasPrefix(path, "page/"):
		return renderPage(strings.TrimPrefix(path, "page/"))
	case strings.HasPrefix(path, "player/"):
		return renderPlayer(address(strings.TrimPrefix(path, "player/")))
	}
	return notFound()
}

func nav() string {
	return "[Home](" + Base + ") · [How it works](" + Base + ":how) · [Rulings](" + Base + ":rulings) · [Leaderboard](" + Base + ":leaderboard) · [Council](" + Base + ":council)\n\n"
}

func claimLine(c *Claim) string {
	return "**[#" + strconv.Itoa(c.ID) + "](" + claimLink(c.ID) + ")** " + c.Text + "  \n`" + bar(c.YesBP()) + "` **" + pct(c.YesBP()) + " FACT** · " + statusText(c) + " · " + itoa(c.Volume) + " pts bet\n\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🔎 BalaBlu\n\n**The crypto encyclopedia where every fact has odds.** Read a claim, back FACT or BALABLU (bla-bla) with free practice points, and watch the odds move. Anyone can challenge a claim with evidence and a bond; the crowd settles it, and winners collect.\n\n")
	b.WriteString(nav())
	b.WriteString("**" + strconv.Itoa(len(claims)) + "** claims · **" + strconv.Itoa(len(players)) + "** players · **" + strconv.Itoa(len(pageOrder)) + "** pages\n\n")
	b.WriteString("## Projects\n\n")
	for _, slug := range pageOrder {
		p := pages[slug]
		if p.Kind != "project" {
			continue
		}
		bp, _, total := ProjectScore(slug)
		line := "- [" + p.Title + "](" + Base + ":page/" + slug + ")"
		if total > 0 {
			line += " — checklist **" + pct(bp) + "**"
		}
		b.WriteString(line + "\n")
	}
	b.WriteString("\n## Encyclopedia\n\n")
	for _, slug := range pageOrder {
		if p := pages[slug]; p.Kind != "project" {
			b.WriteString("- [" + p.Title + "](" + Base + ":page/" + slug + ")\n")
		}
	}
	b.WriteString("\n## Upcoming forecasts\n\n")
	n := 0
	for _, c := range claims {
		if c.Kind == KindForecast && c.Status == StatusOpen {
			n++
			b.WriteString(claimLine(c))
		}
	}
	if n == 0 {
		b.WriteString("_None right now._\n\n")
	}
	b.WriteString("## Latest claims\n\n")
	shown := 0
	for i := len(claims) - 1; i >= 0 && shown < 15; i-- {
		shown++
		b.WriteString(claimLine(claims[i]))
	}
	return b.String()
}

func renderHow() string {
	return "# How it works\n\n" +
		"1. **Join** (Actions tab → `Join`): " + strconv.Itoa(StartPoints) + " free practice points. They have no money value. `Daily` pays a bonus every day; streaks pay more.\n" +
		"2. **Bet** (`Bet`): `fact` = true for FACT or false for BALABLU, 1 to " + strconv.Itoa(MaxBet) + " points. Going against the crowd buys more shares. `Sell` cashes out early.\n" +
		"3. **Challenge** (`Challenge`): think a claim is settled already? Say FACT or BALABLU, add a source, and post a " + strconv.Itoa(BaseBond) + "-point bond. Trading pauses.\n" +
		"4. **Object** (`Object`): disagree with a ruling? Post double the last bond with your own source; the proposal flips. The third objection goes to the council.\n" +
		"5. **Finalize** (`Finalize`): once a window passes with no objection, anyone settles it. Losing bonds pay the winning ones, and every winning share pays 1 point (`Collect`).\n" +
		"6. **Corrections:** a BALABLU ruling can carry the corrected sentence, which opens as a new claim.\n" +
		"7. **Projects** (`ProposeProject`): open a project page with the standard due-diligence checklist (audit, team, supply, mint, exploits, open source).\n" +
		"8. **Reputation:** your truth score is how often you called settled claims right. Score 70+ over 10+ claims and `JoinCouncil` gives you a seat.\n\n" +
		"No wallet? Play as a guest in the BalaBlu web app.\n\n" + nav()
}

func renderClaim(id int) string {
	c := getClaim(id)
	if c == nil {
		return notFound()
	}
	var b strings.Builder
	b.WriteString("# Claim #" + strconv.Itoa(c.ID) + "\n\n> " + c.Text + "\n\n")
	b.WriteString("`" + bar(c.YesBP()) + "` **" + pct(c.YesBP()) + " FACT** · " + statusText(c) + "\n\n")
	if c.Rule != "" {
		b.WriteString("**How it is judged:** " + c.Rule + "\n\n")
	}
	if c.Settles != 0 {
		b.WriteString("**Settles:** " + time.Unix(c.Settles, 0).UTC().Format("2 Jan 2006 15:04 UTC") + ", from " + c.SettleBy + "\n\n")
	}
	if c.CorrectedBy != 0 {
		b.WriteString("**Corrected by** [claim #" + strconv.Itoa(c.CorrectedBy) + "](" + claimLink(c.CorrectedBy) + ")\n\n")
	}
	if c.Corrects != 0 {
		b.WriteString("**Corrects** [claim #" + strconv.Itoa(c.Corrects) + "](" + claimLink(c.Corrects) + ")\n\n")
	}
	b.WriteString("- Points bet: " + itoa(c.Volume) + "\n- Players: " + strconv.Itoa(len(c.Traders)) + "\n- Proposed by: " + short(c.Author) + "\n")
	if p := pages[c.PageSlug]; p != nil {
		b.WriteString("- Page: [" + p.Title + "](" + Base + ":page/" + p.Slug + ")\n")
	}
	if r := c.Ruling; r != nil {
		b.WriteString("\n## Ruling\n\nProposed: **" + strings.ToUpper(statusName(r.Proposed)) + "** · objections " + strconv.Itoa(r.Objections) + " of " + strconv.Itoa(MaxObjects))
		if r.Deadline != 0 && !c.Settled() {
			b.WriteString(" · window closes " + time.Unix(r.Deadline, 0).UTC().Format("2 Jan 15:04 UTC"))
		}
		b.WriteString("\n\n")
		for _, bd := range r.Bonds {
			b.WriteString("- " + short(bd.Who) + " bonded **" + itoa(bd.Amount) + "** on " + strings.ToUpper(statusName(outcomeOf(bd.Fact))))
			if bd.Paid > 0 {
				b.WriteString(", paid " + itoa(bd.Paid))
			}
			b.WriteString("\n")
		}
	}
	if len(c.Sources) > 0 {
		b.WriteString("\n## Evidence\n\n")
		for _, s := range c.Sources {
			b.WriteString("> " + s.Quote + "\n>\n> — [" + s.URL + "](" + s.URL + ")\n\n")
		}
	}
	b.WriteString("\n" + nav())
	return b.String()
}

// linkClaims turns "[#12]" in a page body into a live odds link.
func linkClaims(body string) string {
	var b strings.Builder
	for {
		i := strings.Index(body, "[#")
		if i < 0 {
			b.WriteString(body)
			break
		}
		j := strings.Index(body[i:], "]")
		if j < 0 {
			b.WriteString(body)
			break
		}
		id, err := strconv.Atoi(body[i+2 : i+j])
		c := getClaim(id)
		b.WriteString(body[:i])
		if err != nil || c == nil {
			b.WriteString(body[i : i+j+1])
		} else {
			label := pct(c.YesBP()) + " FACT"
			switch c.Status {
			case StatusFact:
				label = "FACT ✅"
			case StatusBalablu:
				label = "BALABLU 🙅"
			case StatusVoid:
				label = "withdrawn"
			}
			b.WriteString("[**" + label + "**](" + claimLink(id) + ")")
		}
		body = body[i+j+1:]
	}
	return b.String()
}

func renderPage(slug string) string {
	p := pages[slug]
	if p == nil {
		return notFound()
	}
	var b strings.Builder
	b.WriteString(linkClaims(p.Body) + "\n\n")
	if bp, settled, total := ProjectScore(slug); total > 0 {
		b.WriteString("**Checklist score: " + pct(bp) + "** (" + strconv.Itoa(settled) + " of " + strconv.Itoa(total) + " items settled)\n\n")
	}
	b.WriteString("## Claims on this page\n\n")
	n := 0
	for _, c := range claims {
		if c.PageSlug == slug {
			n++
			b.WriteString("- [#" + strconv.Itoa(c.ID) + "](" + claimLink(c.ID) + ") " + c.Text + " — **" + pct(c.YesBP()) + " FACT**, " + statusText(c) + "\n")
		}
	}
	if n == 0 {
		b.WriteString("_None yet._\n")
	}
	b.WriteString("\n_Version " + strconv.Itoa(p.Version) + "._\n\n" + nav())
	return b.String()
}

func renderRulings() string {
	var b strings.Builder
	b.WriteString("# Rulings\n\nEvery claim that has been challenged, newest first.\n\n")
	n := 0
	for i := len(claims) - 1; i >= 0; i-- {
		c := claims[i]
		if c.Ruling == nil {
			continue
		}
		n++
		b.WriteString("- [#" + strconv.Itoa(c.ID) + "](" + claimLink(c.ID) + ") " + c.Text + " — " + statusText(c) + "\n")
	}
	if n == 0 {
		b.WriteString("_No rulings yet._\n")
	}
	return b.String() + "\n" + nav()
}

func renderLeaderboard() string {
	var b strings.Builder
	key := seasonOf(time.Now().Unix())
	b.WriteString("# Leaderboard\n\n## Season " + key + "\n\nRealized profit this month.\n\n")
	for i, r := range topSeason(key, 10) {
		b.WriteString(strconv.Itoa(i+1) + ". [" + short(r.who) + "](" + Base + ":player/" + string(r.who) + ") — **" + itoa(r.score) + "** pts\n")
	}
	b.WriteString("\n## All time (wallets)\n\nNet worth = free points + open bets at today's odds.\n\n")
	for i, r := range topPlayers(10, false) {
		b.WriteString(strconv.Itoa(i+1) + ". [" + short(r.who) + "](" + Base + ":player/" + string(r.who) + ") — **" + itoa(r.score) + "** pts\n")
	}
	return b.String() + "\n" + nav()
}

func renderPlayer(who address) string {
	var b strings.Builder
	b.WriteString("# Player " + short(who) + "\n\n")
	if !joined[who] {
		return b.String() + "_This address has not joined yet._\n\n" + nav()
	}
	st := statsOf(who)
	b.WriteString("- Truth score: **" + itoa(TruthScore(st)) + "** (" + strconv.Itoa(st.Correct) + " right of " + strconv.Itoa(st.Settled) + " settled)\n")
	b.WriteString("- Free points: **" + itoa(balances[who]) + "** · net worth **" + itoa(netWorth(who)) + "**\n")
	b.WriteString("- Rulings won: " + strconv.Itoa(st.RulingsWon) + " · sources added: " + strconv.Itoa(st.Sources) + " · streak: " + strconv.Itoa(st.Streak) + " days\n\n## Bets\n\n")
	n := 0
	for _, c := range claims {
		p := c.Pos[who]
		if p == nil {
			continue
		}
		n++
		b.WriteString("- [#" + strconv.Itoa(c.ID) + "](" + claimLink(c.ID) + ") " + itoa(p.Yes) + " FACT / " + itoa(p.No) + " BALABLU shares · " + statusText(c))
		if p.Collected {
			b.WriteString(" · collected")
		}
		b.WriteString("\n")
	}
	if n == 0 {
		b.WriteString("_No bets yet._\n")
	}
	return b.String() + "\n" + nav()
}

func renderCouncil() string {
	var b strings.Builder
	b.WriteString("# Council\n\nThe council decides rulings that drew three objections, and can open a ruling without a bond (anyone can object). An escalated ruling is decided when " + strconv.Itoa(councilNeed()) + " of " + strconv.Itoa(len(councilList)) + " members agree. Players with 10+ settled calls and a truth score of 70+ can join with `JoinCouncil`.\n\n")
	for _, a := range councilList {
		b.WriteString("- `" + string(a) + "`\n")
	}
	return b.String() + "\n" + nav()
}
