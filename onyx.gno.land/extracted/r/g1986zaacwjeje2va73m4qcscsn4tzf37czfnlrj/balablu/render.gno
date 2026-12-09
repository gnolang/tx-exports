package balablu

// Render draws every page of the realm in gnoweb (gno.land's web viewer).
// The full BalaBlu web app reads the same data from Render("api/…").

import (
	"strconv"
	"strings"
)

// Base is this realm's web path. deploy.sh swaps in the real one.
const Base = "/r/g1986zaacwjeje2va73m4qcscsn4tzf37czfnlrj/balablu"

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
	return "[Home](" + Base + ") · [How to play](" + Base + ":how) · [Leaderboard](" + Base + ":leaderboard) · [Council](" + Base + ":council)\n\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🔎 BalaBlu\n\n**The encyclopedia where every fact has odds.** Read a claim, back FACT or BALABLU (bla-bla) with free practice points, and watch the odds move. A council settles the truth, and winners collect.\n\n")
	b.WriteString(nav())
	b.WriteString("**" + strconv.Itoa(len(claims)) + "** claims · **" + strconv.Itoa(len(players)) + "** players · **" + strconv.Itoa(len(pageOrder)) + "** pages\n\n")
	b.WriteString("## Encyclopedia\n\n")
	for _, slug := range pageOrder {
		b.WriteString("- [" + pages[slug].Title + "](" + Base + ":page/" + slug + ")\n")
	}
	b.WriteString("\n## Latest claims\n\n")
	if len(claims) == 0 {
		b.WriteString("_No claims yet._\n")
	}
	shown := 0
	for i := len(claims) - 1; i >= 0 && shown < 25; i-- {
		c := claims[i]
		shown++
		b.WriteString("**[#" + strconv.Itoa(c.ID) + "](" + claimLink(c.ID) + ")** " + c.Text + "  \n")
		b.WriteString("`" + bar(c.YesBP()) + "` **" + pct(c.YesBP()) + " FACT** · " + statusText(c) + " · " + itoa(c.Volume) + " pts bet\n\n")
	}
	return b.String()
}

func renderHow() string {
	return "# How to play\n\n" +
		"1. **Join** (Actions tab → `Join`): you get " + strconv.Itoa(StartPoints) + " free practice points. They have no money value.\n" +
		"2. **Pick a claim.** The bar shows how sure the crowd is that it is a FACT.\n" +
		"3. **Bet** (`Bet`): claim number, `fact` = true for FACT or false for BALABLU, and 1 to " + strconv.Itoa(MaxBet) + " points. Going against the crowd buys more shares.\n" +
		"4. **Changed your mind?** `Sell` cashes your shares out at today's odds.\n" +
		"5. **The council settles** each claim by its rule. Every winning share pays 1 point.\n" +
		"6. **Collect** (`Collect`) your winnings.\n" +
		"7. **Add evidence** (`AddSource`) or **propose your own claim** (`Propose`, up to " + strconv.Itoa(MaxOpenBy) + " open at a time).\n\n" +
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
	b.WriteString("- Points bet: " + itoa(c.Volume) + "\n- Players: " + strconv.Itoa(len(c.Traders)) + "\n- Proposed by: " + short(c.Author) + "\n")
	f, bl := c.tally()
	b.WriteString("- Council: " + strconv.Itoa(f) + " FACT, " + strconv.Itoa(bl) + " BALABLU (needs " + strconv.Itoa(councilNeed()) + ")\n")
	if p := pages[c.PageSlug]; p != nil {
		b.WriteString("- Page: [" + p.Title + "](" + Base + ":page/" + p.Slug + ")\n")
	}
	if len(c.Sources) > 0 {
		b.WriteString("\n## Evidence\n\n")
		for _, s := range c.Sources {
			b.WriteString("> " + s.Quote + "\n>\n> — [" + s.URL + "](" + s.URL + ")\n\n")
		}
	}
	if c.Status == StatusOpen {
		b.WriteString("\n**Bet on it:** Actions tab → `Bet` with claimID " + strconv.Itoa(c.ID) + ".\n\n")
	} else {
		b.WriteString("\n**Settled.** Winners: Actions tab → `Collect` with claimID " + strconv.Itoa(c.ID) + ".\n\n")
	}
	b.WriteString(nav())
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
			if c.Status == StatusFact {
				label = "FACT ✅"
			} else if c.Status == StatusBalablu {
				label = "BALABLU 🙅"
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
	b.WriteString(linkClaims(p.Body) + "\n\n## Claims on this page\n\n")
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

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# Leaderboard\n\nNet worth = free points + open bets at today's odds.\n\n")
	rows := topPlayers(20, false)
	if len(rows) == 0 {
		b.WriteString("_No wallet players yet. Be the first to Join!_\n")
	}
	for i, r := range rows {
		b.WriteString(strconv.Itoa(i+1) + ". [" + short(r.who) + "](" + Base + ":player/" + string(r.who) + ") — **" + itoa(r.nw) + "** pts\n")
	}
	b.WriteString("\n" + nav())
	return b.String()
}

func renderPlayer(who address) string {
	var b strings.Builder
	b.WriteString("# Player " + short(who) + "\n\n")
	if !joined[who] {
		return b.String() + "_This address has not joined yet._\n\n" + nav()
	}
	b.WriteString("- Free points: **" + itoa(balances[who]) + "**\n- Net worth: **" + itoa(netWorth(who)) + "**\n\n## Bets\n\n")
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
	b.WriteString("# Council\n\nThe council settles claims by their rules. A claim is settled when " + strconv.Itoa(councilNeed()) + " of " + strconv.Itoa(len(councilList)) + " members agree.\n\n")
	for _, a := range councilList {
		b.WriteString("- `" + string(a) + "`\n")
	}
	return b.String() + "\n" + nav()
}
