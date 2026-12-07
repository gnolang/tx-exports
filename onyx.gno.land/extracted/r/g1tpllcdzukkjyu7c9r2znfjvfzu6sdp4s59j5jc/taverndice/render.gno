package taverndice

import (
	"strconv"
	"strings"
)

// Render is the gnoweb view of the hall.
//
// Paths:
//   ""               the tavern hall: intro, leaderboard, recent rolls
//   "leaderboard"    the full leaderboard with every patron
//   "patron/<addr>"  one patron's record card
func Render(path string) string {
	if path == "leaderboard" {
		return renderLeaderboard(-1)
	}
	if strings.HasPrefix(path, "patron/") {
		return renderPatron(strings.TrimPrefix(path, "patron/"))
	}
	return renderHall()
}

func renderHall() string {
	out := "# 🍺 The Gnome Tavern — Dice Hall\n\n"
	out += "Welcome, traveler. This tavern lives entirely on Gno.land: " +
		"pull up a stool, roll the bone dice, and climb the leaderboard. " +
		"Doubles pour an ale on the house (**+10**), and a roll of 7 or 11 " +
		"breathes dragon fire (**+15**).\n\n"
	out += "**Hall record:** " + strconv.Itoa(len(patronList)) + " patrons, " +
		strconv.Itoa(totalRolls) + " rolls so far.\n\n"
	out += "## 🎲 How to play\n\n"
	out += "1. Open the **Actions** tab of this page (or use `gnokey maketx call`).\n"
	out += "2. Call **Register** with your tavern name.\n"
	out += "3. Call **Roll** — two dice, instant points, on-chain forever.\n"
	out += "4. Come back and defend your seat at the top of the board.\n\n"
	out += renderLeaderboard(10)
	out += renderRecent()
	return out
}

func renderLeaderboard(limit int) string {
	out := "## 🏆 Leaderboard\n\n"
	if len(patronList) == 0 {
		return out + "No patrons yet — the first stool is yours.\n"
	}
	out += "| # | Patron | Title | Score | Games | Best roll | Doubles | Jackpots |\n"
	out += "|---|--------|-------|-------|-------|-----------|---------|----------|\n"
	board := sortedPatrons()
	n := len(board)
	if limit >= 0 && n > limit {
		n = limit
	}
	for i := 0; i < n; i++ {
		p := board[i]
		out += "| " + strconv.Itoa(i+1) +
			" | [" + p.Name + "](patron/" + p.Addr.String() + ")" +
			" | " + TitleFor(p.Score) +
			" | " + strconv.Itoa(p.Score) +
			" | " + strconv.Itoa(p.Games) +
			" | " + strconv.Itoa(p.Best) +
			" | " + strconv.Itoa(p.Doubles) +
			" | " + strconv.Itoa(p.Jackpots) + " |\n"
	}
	if limit >= 0 && len(board) > limit {
		out += "\n[Full leaderboard](leaderboard)\n"
	}
	return out + "\n"
}

func renderRecent() string {
	if len(recent) == 0 {
		return "## 🕯️ Recent rolls\n\nThe dice are still cold. Be the first to roll.\n"
	}
	out := "## 🕯️ Recent rolls\n\n"
	for _, r := range recent {
		line := "- **" + r.Name + "** rolled " + strconv.Itoa(r.D1) + " + " + strconv.Itoa(r.D2) +
			" → **" + strconv.Itoa(r.Points) + " points**"
		if r.Note != "" {
			line += " — " + r.Note + "!"
		}
		out += line + "\n"
	}
	return out
}

func renderPatron(addrStr string) string {
	p := patrons[address(addrStr)]
	if p == nil {
		return "# Unknown patron\n\nNo patron with address `" + addrStr + "` has entered the hall yet.\n\n[Back to the hall]()\n"
	}
	out := "# 🍺 " + p.Name + "\n\n"
	out += "- **Title:** " + TitleFor(p.Score) + "\n"
	out += "- **Address:** `" + p.Addr.String() + "`\n"
	out += "- **Score:** " + strconv.Itoa(p.Score) + "\n"
	out += "- **Games:** " + strconv.Itoa(p.Games) + "\n"
	out += "- **Best roll:** " + strconv.Itoa(p.Best) + " points\n"
	out += "- **Doubles:** " + strconv.Itoa(p.Doubles) + "\n"
	out += "- **Dragon's Breath jackpots:** " + strconv.Itoa(p.Jackpots) + "\n"
	out += "\n[Back to the hall]() · [Full leaderboard](leaderboard)\n"
	return out
}
