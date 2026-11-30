package taverndice

import (
	"gno.land/p/nt/ufmt/v0"
)

// Render serves the tavern board as Markdown (shown by gnoweb).
func Render(_ string) string {
	out := "# 🍺 Gnome Tavern — Dice of the Gnome\n\n"
	out += "Roll 3 dice against the Tavern Keeper. Higher total wins the round.\n\n"
	out += "## How to play\n\n"
	out += "- Call `Roll` with no coins attached for a **free round**.\n"
	out += "- Or attach ugnot (`-send 1000ugnot`) to **wager**: win pays 2x your stake from the pot, lose sends it to the pot, draw refunds it.\n"
	out += "- Wager limits: 100–100000 ugnot per roll. A wager is only accepted when the pot can cover the win.\n"
	out += "- Win = 10 points (+1 🍺 mug). Streak x2 at 3 wins, x3 at 5 wins. Draw = 2 points.\n"
	out += "- Happy Hour (every 4th hour, UTC): wins pay **double points**.\n\n"

	if isHappyHour() {
		out += "🎉 **HAPPY HOUR is on right now — wins pay double points!**\n\n"
	}

	out += ufmt.Sprintf("**Pot:** %d ugnot &nbsp;|&nbsp; **Rounds played:** %d &nbsp;|&nbsp; **Players:** %d\n\n",
		pot, totalRounds, len(players))

	out += "## 🏆 Leaderboard\n\n"
	top := Leaderboard(10)
	if len(top) == 0 {
		out += "No players yet. Be the first to roll!\n\n"
	} else {
		out += "| # | Player | Points | W | L | D | Best streak | 🍺 |\n"
		out += "|---|--------|--------|---|---|---|-------------|----|\n"
		for i, p := range top {
			out += ufmt.Sprintf("| %d | %s | %d | %d | %d | %d | %d | %d |\n",
				i+1, p.addr.String(), p.points, p.wins, p.losses, p.draws, p.bestStreak, p.mugs)
		}
		out += "\n"
	}

	out += "## 🎲 Recent rounds\n\n"
	recent := RecentRounds(10)
	if len(recent) == 0 {
		out += "No rounds yet.\n"
	} else {
		out += "| Player | You | Keeper | Result | Stake | Payout | Points |\n"
		out += "|--------|-----|--------|--------|-------|--------|--------|\n"
		for _, r := range recent {
			out += ufmt.Sprintf("| %s | %d+%d+%d=%d | %d+%d+%d=%d | %s | %d | %d | %d |\n",
				r.player.String(),
				r.pDice[0], r.pDice[1], r.pDice[2], r.pTotal,
				r.kDice[0], r.kDice[1], r.kDice[2], r.kTotal,
				r.outcome, r.stake, r.payout, r.points)
		}
	}
	return out
}
