package tavernlens

import (
	"strconv"
	"strings"
)

// Render returns the board as Markdown: a short intro, then a table of
// every registered realm ordered by average score, with links to the
// realm pages and to the call forms for RegisterRealm and ReviewRealm.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Tavern Lens — Gno Realm Due-Diligence Board\n\n")
	b.WriteString("A community board for Gno.land realms. Register a realm, ")
	b.WriteString("review it 1-5, and see what the tavern thinks before you ")
	b.WriteString("trust it with your GNOT.\n\n")
	b.WriteString("## Leaderboard\n\n")
	sorted := sortedRealms()
	if len(sorted) == 0 {
		b.WriteString("No realms on the board yet. Be the first to register one.\n")
	} else {
		b.WriteString("| # | Realm | Category | Avg | Reviews |\n")
		b.WriteString("|---:|-------|----------|----:|--------:|\n")
		for i, r := range sorted {
			avg := AverageScore(r.ID)
			b.WriteString("| " + strconv.Itoa(i+1) + " | [" + r.Name + "](" + r.Path + ") | " + r.Category + " | " + formatAvg(avg) + " | " + strconv.Itoa(r.ReviewCount) + " |\n")
		}
	}
	b.WriteString("\n---\n\n")
	b.WriteString("## How to use it\n\n")
	b.WriteString("- Register a realm: `RegisterRealm(path, name, category)` — category is one of tool, defi, game, social, infra, other.\n")
	b.WriteString("- Review a realm: `ReviewRealm(id, score, comment)` — score 1-5, comment up to 280 characters. Reviewing again updates your earlier review.\n")
	b.WriteString("- Read the board: `TopRealms(n)`, `GetRealm(id)`, `AverageScore(id)`, `RealmCount()`.\n")
	return b.String()
}
