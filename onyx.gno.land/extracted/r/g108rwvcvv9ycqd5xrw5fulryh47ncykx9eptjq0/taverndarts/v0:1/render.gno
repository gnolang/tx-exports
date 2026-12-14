package taverndarts

import (
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render is the whole front page of the tavern: the leaderboard, the open
// and active matches, and how to play. Player names are caller-supplied, so
// every name goes through sanitize.InlineText before it reaches the page.
func Render(_ string) string {
	out := "# Tavern Darts\n\n"
	out += "Darts at the Gnome Tavern. Two players, three darts a turn, first to 100 points takes the match.\n\n"

	// Leaderboard.
	out += "## Leaderboard\n\n"
	top := topPlayers(10)
	if len(top) == 0 {
		out += "No players yet. Be the first to throw.\n\n"
	} else {
		for i, p := range top {
			out += ufmt.Sprintf("%d. %s - %d wins, %d matches, %d points\n", i+1, sanitize.InlineText(displayName(p.Addr)), p.Wins, p.Played, p.Points)
		}
		out += "\n"
	}

	// Open matches waiting for a challenger.
	out += "## Open matches\n\n"
	anyOpen := false
	for _, m := range matches {
		if m.Status == StatusOpen {
			anyOpen = true
			out += ufmt.Sprintf("- Match #%d: %s is waiting for a challenger. Call JoinMatch(%d).\n", m.ID, sanitize.InlineText(displayName(m.Player1)), m.ID)
		}
	}
	if !anyOpen {
		out += "None. Call CreateMatch() to open one.\n"
	}
	out += "\n"

	// Active matches.
	out += "## Active matches\n\n"
	anyActive := false
	for _, m := range matches {
		if m.Status == StatusActive {
			anyActive = true
			turnName := displayName(m.Player1)
			if m.Turn == 1 {
				turnName = displayName(m.Player2)
			}
			out += ufmt.Sprintf("- Match #%d: %s %d - %d %s. Turn: %s, darts left: %d.\n", m.ID, sanitize.InlineText(displayName(m.Player1)), m.Score1, m.Score2, sanitize.InlineText(displayName(m.Player2)), sanitize.InlineText(turnName), m.DartsLeft)
		}
	}
	if !anyActive {
		out += "None.\n"
	}
	out += "\n"

	// Recently finished matches, newest first, at most 5.
	out += "## Recent results\n\n"
	shown := 0
	for i := len(matches) - 1; i >= 0 && shown < 5; i-- {
		m := matches[i]
		if m.Status == StatusFinished {
			shown++
			out += ufmt.Sprintf("- Match #%d: %s beat %s, %d - %d.\n", m.ID, sanitize.InlineText(displayName(m.Winner)), sanitize.InlineText(displayName(loserOf(m))), m.Score1, m.Score2)
		}
	}
	if shown == 0 {
		out += "No finished matches yet.\n"
	}
	out += "\n"

	// How to play.
	out += "## How to play\n\n"
	out += "1. Call CreateMatch() to open a match, or JoinMatch(id) to take an open seat.\n"
	out += "2. On your turn, call ThrowDart(id, target) with a number 1-20 or 25 for the bull.\n"
	out += "3. Small numbers are easy to hit, the bull is hard: 1-5 hit 90% of the time, 6-10 80%, 11-15 70%, 16-20 60%, bull 40%.\n"
	out += "4. Three darts per turn, then play passes over. First to 100 points wins.\n"
	out += "5. Call SetName(name) to put your name on the board instead of your address.\n\n"
	out += "Free to play apart from gas. No admin, no fees, no house cut.\n"
	return out
}

// loserOf returns the losing player of a finished match.
func loserOf(m *Match) address {
	if m.Winner == m.Player1 {
		return m.Player2
	}
	return m.Player1
}
