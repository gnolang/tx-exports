package day100

import (
	"strconv"
	"strings"

	"gno.land/p/moul/realmpath/v0"
	"gno.land/p/moul/txlink/v0"

	"gno.land/p/nym-finney001/milestone"

	susers "gno.land/r/sys/users"
)

const (
	wallPreview = 10 // claims shown on the home page
	wallPage    = 50 // claims per page on the wall
	topAppsRows = 10 // rows on the leaderboard
)

// Render serves the realm's pages on gno.land:
//
//	""               the home page: countdown, leaderboard and newest claims
//	"wall?page=N"    every claim, newest first, 50 per page
//	"badge/<who>"    one badge, by g1 address or @username
func Render(path string) string {
	req := realmpath.Parse(path)
	switch {
	case req.Path == "":
		return renderHome()
	case req.Path == "wall":
		page, err := strconv.Atoi(req.Query.Get("page"))
		if err != nil || page < 1 {
			page = 1
		}
		return renderWall(page)
	case strings.HasPrefix(req.Path, "badge/"):
		return renderBadge(strings.TrimPrefix(req.Path, "badge/"))
	}
	return "# Page not found\n\n[Back to Day 100](" + homeURL() + ")\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Day 100\n\n")
	if !onMainnet {
		b.WriteString("> You're on a test network. Badges claimed here are for testing; the real Day 100 badge is on gno.land mainnet.\n\n")
	}
	b.WriteString("**gno.land mainnet turns 100 days old on December 21, 2026.**\n\n")
	b.WriteString("```\n" + pixelText("100") + "```\n\n")
	b.WriteString(countdown(Today()) + "\n\n")

	n := TotalBadges()
	b.WriteString("**" + commas(int64(n)) + " " + plural(n, "badge", "badges") + " claimed so far.**\n\n")
	b.WriteString(foundingNote(Today(), FoundingBadges()) + "\n\n")
	if paused {
		b.WriteString("> Claims are paused for now.\n\n")
	} else {
		b.WriteString("### [Claim your free Day 100 badge](" + claimURL() + ")\n\n")
		b.WriteString("It's free: you only pay the network fee. In the form, you can enter the path of the app that made your first 100 days to vote for it, or leave it empty.\n\n")
	}
	if siteURL != "" {
		b.WriteString("See your first 100 days as a story: [" + strings.TrimPrefix(siteURL, "https://") + "](" + siteURL + ")\n\n")
	}

	b.WriteString("## Top apps of the first 100 days\n\n")
	top := TopApps(topAppsRows)
	if len(top) == 0 {
		b.WriteString("No votes yet. Claim a badge and vote for your favourite app.\n\n")
	} else {
		b.WriteString("Voted by badge holders.\n\n| # | App | Votes |\n|---|---|---|\n")
		for i, row := range top {
			b.WriteString("| " + strconv.Itoa(i+1) + " | " + realmLink(row.Path) + " | " + commas(int64(row.Votes)) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## The wall\n\n")
	if n == 0 {
		b.WriteString("Nobody has claimed a badge yet. Be the first.\n\n")
	} else {
		b.WriteString("Newest first. Open a badge to see its artwork, drawn by this realm.\n\n")
		writeClaims(&b, badges.Latest(0, wallPreview))
		b.WriteString("\n")
		if n > wallPreview {
			b.WriteString("[See all " + commas(int64(n)) + " →](" + homeURL() + ":wall)\n\n")
		}
	}

	b.WriteString("## For builders\n\n")
	b.WriteString("Check the badge from your own realm:\n\n")
	b.WriteString("```go\nimport \"" + selfPath + "\"\n\nif day100.HasBadge(addr) {\n\t// welcome an early gno.land user\n}\nif day100.IsFounding(addr) {\n\t// they claimed on or before Day 100\n}\n```\n\n")
	b.WriteString("The register behind this page is a reusable package: " + pkgLink(milestonePath()) + ".\n\n")
	b.WriteString("See it in use: " + realmLink(tavernPath()) + " is a guestbook only badge holders can sign.\n\n")
	b.WriteString("---\n\n*An independent project made for the Gnome Tavern hackathon. Not affiliated with gno.land or NewTendermint.*\n")
	return b.String()
}

func renderWall(page int) string {
	var b strings.Builder
	n := TotalBadges()
	pages := badges.Pages(wallPage)
	if pages == 0 {
		pages = 1
	}
	if page > pages {
		page = pages
	}
	b.WriteString("# The Day 100 wall\n\n")
	b.WriteString(commas(int64(n)) + " " + plural(n, "badge", "badges") + ", newest first. Page " + strconv.Itoa(page) + " of " + strconv.Itoa(pages) + ".\n\n")
	if n > 0 {
		writeClaims(&b, badges.Latest((page-1)*wallPage, wallPage))
		b.WriteString("\n")
	}
	var nav []string
	if page > 1 {
		nav = append(nav, "[← Newer]("+homeURL()+":wall?page="+strconv.Itoa(page-1)+")")
	}
	nav = append(nav, "[Day 100]("+homeURL()+")")
	if page < pages {
		nav = append(nav, "[Older →]("+homeURL()+":wall?page="+strconv.Itoa(page+1)+")")
	}
	b.WriteString(strings.Join(nav, " · ") + "\n")
	return b.String()
}

func renderBadge(who string) string {
	addr, ok := resolve(who)
	if !ok {
		return "# Unknown address\n\n`" + safeText(who) + "` is not a g1 address or a registered username.\n\n[Back to Day 100](" + homeURL() + ")\n"
	}
	c, found := badges.Get(addr)
	if !found {
		return "# No badge yet\n\n" + displayName(addr) + " hasn't claimed a Day 100 badge.\n\n[Claim yours](" + claimURL() + ") · [Back to Day 100](" + homeURL() + ")\n"
	}
	claimDay := DayOf(c.Time)
	founding := isFoundingDay(claimDay)
	var b strings.Builder
	b.WriteString("# Day 100 badge #" + strconv.Itoa(c.Serial) + "\n\n")
	b.WriteString("![Day 100 badge #" + strconv.Itoa(c.Serial) + "](" + badgeImage(c.Serial, displayName(addr), claimDay, founding) + ")\n\n")
	when := "on **" + dayLabel(claimDay) + "**"
	if claimDay < 0 {
		when = "before mainnet's first day"
	}
	b.WriteString("**" + displayName(addr) + "** claimed it " + when + " (" + c.Time.UTC().Format("January 2, 2006") + "), at block " + commas(c.Height) + ".\n\n")
	if founding {
		b.WriteString("This is a **Founding badge**: it was claimed on or before Day 100. Any realm can check it with `day100.IsFounding`.\n\n")
	}
	if c.Note != "" {
		b.WriteString("Voted for " + realmLink(c.Note) + " as the app that made their first 100 days.\n\n")
	}
	b.WriteString("Address: `" + addr.String() + "`\n\n")
	b.WriteString("[Back to Day 100](" + homeURL() + ")\n")
	return b.String()
}

func writeClaims(b *strings.Builder, claims []milestone.Claim) {
	b.WriteString("| # | Who | Claimed on | Voted for |\n|---|---|---|---|\n")
	for _, c := range claims {
		fav := "–"
		if c.Note != "" {
			fav = realmLink(c.Note)
		}
		when := dayLabel(DayOf(c.Time))
		if isFoundingDay(DayOf(c.Time)) {
			when += " · Founding"
		}
		b.WriteString("| [" + strconv.Itoa(c.Serial) + "](" + homeURL() + ":badge/" + c.Addr.String() + ") | " +
			displayName(c.Addr) + " | " + when + " | " + fav + " |\n")
	}
}

// foundingNote explains Founding badges and says how many exist.
func foundingNote(today, count int) string {
	if today <= FoundingLastDay {
		return "Badges claimed on or before **Day 100** (December 21, 2026, UTC) are **Founding badges**: " + commas(int64(count)) + " so far. " +
			"The chain stamps each claim with the day of its block, so nobody can backdate one."
	}
	return "**Founding badges** closed at the end of Day 100. There are " + commas(int64(count)) + ", and there will never be more."
}

// dayLabel names a gno.land day. Days before mainnet's first day only
// happen on test chains whose clocks start in the past.
func dayLabel(day int) string {
	if day < 0 {
		return "Before launch"
	}
	return "Day " + strconv.Itoa(day)
}

// countdown describes today relative to Day 100, with a progress bar.
func countdown(today int) string {
	switch {
	case today < 0:
		return "gno.land mainnet hasn't started its first day yet."
	case today < 100:
		left := 100 - today
		return "Today is **Day " + strconv.Itoa(today) + "** of 100 · " + strconv.Itoa(left) + " " + plural(left, "day", "days") + " to go\n\n`" + progressBar(today, 100, 20) + "`"
	case today == 100:
		return "**Today is Day 100.** Happy 100 days, gno.land!\n\n`" + progressBar(100, 100, 20) + "`"
	}
	ago := today - 100
	return "Today is **Day " + strconv.Itoa(today) + "**. Day 100 was " + strconv.Itoa(ago) + " " + plural(ago, "day", "days") + " ago."
}

func progressBar(value, max, width int) string {
	filled := value * width / max
	if filled > width {
		filled = width
	}
	return strings.Repeat("█", filled) + strings.Repeat("░", width-filled)
}

// pixelText draws digits in the 3×5 pixel font of the Day 100 logo.
func pixelText(s string) string {
	font := map[rune][5]string{
		'0': {"111", "101", "101", "101", "111"},
		'1': {"010", "110", "010", "010", "111"},
	}
	var b strings.Builder
	for row := 0; row < 5; row++ {
		line := ""
		for i, r := range s {
			if i > 0 {
				line += "  "
			}
			for _, px := range font[r][row] {
				if px == '1' {
					line += "██"
				} else {
					line += "  "
				}
			}
		}
		b.WriteString(strings.TrimRight(line, " ") + "\n")
	}
	return b.String()
}

// resolve accepts a g1 address, a username or an @username.
func resolve(who string) (address, bool) {
	who = strings.TrimPrefix(strings.TrimSpace(who), "@")
	if strings.HasPrefix(who, "g1") {
		addr := address(who)
		return addr, addr.IsValid()
	}
	data, _ := susers.ResolveName(who)
	if data == nil || data.IsDeleted() {
		return "", false
	}
	return data.Addr(), true
}

// displayName shows a registered username, or a shortened address.
func displayName(addr address) string {
	if data := susers.ResolveAddress(addr); data != nil && !data.IsDeleted() {
		return "@" + data.Name()
	}
	s := addr.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func homeURL() string {
	return strings.TrimPrefix(selfPath, chainDomain)
}

// claimURL opens the Claim form of this realm. The realm is named, not taken
// from the caller, so the link is the same wherever Render is called from.
func claimURL() string {
	return txlink.Realm(selfPath).NewLink("Claim").AddArgs("favorite", "").URL()
}

// tavernPath is the holders-only guestbook published next to this realm.
func tavernPath() string {
	return strings.TrimSuffix(selfPath, "day100") + "tavern"
}

func realmLink(path string) string {
	return "[" + path + "](" + strings.TrimPrefix(path, chainDomain) + ")"
}

func pkgLink(path string) string {
	return "[" + path + "](" + strings.TrimPrefix(path, chainDomain) + ")"
}

// milestonePath is the reusable package next to this realm:
// gno.land/r/<ns>/day100 → gno.land/p/<ns>/milestone.
func milestonePath() string {
	parts := strings.Split(selfPath, "/")
	if len(parts) < 3 {
		return ""
	}
	return parts[0] + "/p/" + parts[2] + "/milestone"
}

// safeText keeps user input from breaking out of inline code.
func safeText(s string) string {
	s = strings.ReplaceAll(s, "`", "'")
	if r := []rune(s); len(r) > 64 {
		s = string(r[:64]) + "…"
	}
	return s
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}

// commas formats 1234567 as "1,234,567".
func commas(n int64) string {
	s := strconv.FormatInt(n, 10)
	neg := strings.HasPrefix(s, "-")
	if neg {
		s = s[1:]
	}
	for i := len(s) - 3; i > 0; i -= 3 {
		s = s[:i] + "," + s[i:]
	}
	if neg {
		return "-" + s
	}
	return s
}

