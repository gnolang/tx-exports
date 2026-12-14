package taverndarts

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render is the whole front page of the tavern. Paths:
//   - ""              the board: leaderboard, open/active matches, results
//   - "match/<id>"    one match, throw by throw (spectator view)
//   - "player/<addr>" one player's profile: stats and head-to-head records
//
// Player names are caller-supplied, so every name goes through
// sanitize.InlineText before it reaches the page, and an unknown path is
// never echoed back.
func Render(path string) string {
	if path == "" {
		return renderBoard()
	}
	if strings.HasPrefix(path, "match/") {
		id, err := strconv.Atoi(path[len("match/"):])
		if err != nil {
			return "# Tavern Darts\n\nNo such match.\n"
		}
		return renderMatch(id)
	}
	if strings.HasPrefix(path, "player/") {
		return renderPlayer(path[len("player/"):])
	}
	return "# Tavern Darts\n\nUnknown page. Try the board, match/<id>, or player/<address>.\n"
}

// formatGNOT renders ugnot as GNOT for humans, e.g. 1500000 -> "1.5 GNOT".
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return ufmt.Sprintf("%d GNOT", whole)
	}
	fracStr := strings.TrimRight(ufmt.Sprintf("%06d", frac), "0")
	return ufmt.Sprintf("%d.%s GNOT", whole, fracStr)
}

// stakeNote describes a match's wager for list views.
func stakeNote(m *Match) string {
	if m.Stake <= 0 {
		return "friendly"
	}
	return ufmt.Sprintf("wager %s each, pot %s", formatGNOT(m.Stake), formatGNOT(2*m.Stake))
}

func statusWord(m *Match) string {
	switch m.Status {
	case StatusOpen:
		return "open"
	case StatusActive:
		return "active"
	case StatusFinished:
		return "finished"
	case StatusCancelled:
		return "cancelled"
	}
	return "unknown"
}

func renderBoard() string {
	out := "# Tavern Darts\n\n"
	out += "Darts at the Gnome Tavern. Two players, three darts a turn, first to 100 points takes the match. Friendly, or stake GNOT and the winner takes the pot.\n\n"

	// Leaderboard.
	out += "## Leaderboard\n\n"
	top := topPlayers(10)
	if len(top) == 0 {
		out += "No players yet. Be the first to throw.\n\n"
	} else {
		for i, p := range top {
			out += ufmt.Sprintf("%d. %s - %d wins, %d matches, %d points, streak %d (best %d), %d bullseyes, best score %d",
				i+1, sanitize.InlineText(displayName(p.Addr)), p.Wins, p.Played, p.Points,
				p.Streak, p.BestStreak, p.Bullseyes, p.BestScore)
			if p.PotWon > 0 {
				out += ufmt.Sprintf(", pots won %s", formatGNOT(p.PotWon))
			}
			out += "\n"
		}
		out += "\n"
	}

	// Open matches waiting for a challenger.
	out += "## Open matches\n\n"
	anyOpen := false
	for _, m := range matches {
		if m.Status == StatusOpen {
			anyOpen = true
			out += ufmt.Sprintf("- Match #%d (%s): %s is waiting", m.ID, stakeNote(m),
				sanitize.InlineText(displayName(m.Player1)))
			if len(m.Invited) != 0 {
				out += ufmt.Sprintf(" for %s (rematch of #%d)", sanitize.InlineText(displayName(m.Invited)), m.RematchOf)
			}
			out += ufmt.Sprintf(". Call JoinMatch(%d)", m.ID)
			if m.Stake > 0 {
				out += ufmt.Sprintf(" sending %dugnot", m.Stake)
			}
			out += ".\n"
		}
	}
	if !anyOpen {
		out += "None. Call CreateMatch() to open one, or CreateWagerMatch() with a stake.\n"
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
			out += ufmt.Sprintf("- Match #%d (%s): %s %d - %d %s. Turn: %s, darts left: %d. Spectate at match/%d.\n",
				m.ID, stakeNote(m), sanitize.InlineText(displayName(m.Player1)), m.Score1, m.Score2,
				sanitize.InlineText(displayName(m.Player2)), sanitize.InlineText(turnName), m.DartsLeft, m.ID)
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
			out += ufmt.Sprintf("- Match #%d: %s beat %s, %d - %d",
				m.ID, sanitize.InlineText(displayName(m.Winner)),
				sanitize.InlineText(displayName(loserOf(m))), m.Score1, m.Score2)
			if m.Stake > 0 {
				out += ufmt.Sprintf(", pot %s", formatGNOT(2*m.Stake))
			}
			out += ufmt.Sprintf(". Throw log at match/%d.\n", m.ID)
		}
	}
	if shown == 0 {
		out += "No finished matches yet.\n"
	}
	out += "\n"

	// How to play.
	out += "## How to play\n\n"
	out += "1. Call CreateMatch() to open a friendly match, or CreateWagerMatch() sending your stake in ugnot. JoinMatch(id) takes the open seat; a wager seat needs exactly the same stake sent with the call.\n"
	out += "2. On your turn, call ThrowDart(id, target) with a number 1-20 or 25 for the bull.\n"
	out += "3. Small numbers are easy to hit, the bull is hard: 1-5 hit 90% of the time, 6-10 80%, 11-15 70%, 16-20 60%, bull 40%.\n"
	out += "4. Three darts per turn, then play passes over. First to 100 points wins, and takes the whole pot in a wager match.\n"
	out += "5. Call SetName(name) to put your name on the board instead of your address.\n"
	out += "6. Lost a close one? CreateRematch(id) or CreateWagerRematch(id) invites the same opponent back. CancelMatch(id) refunds an unjoined match; a match untouched for 3 days can be refunded by anyone via ClaimStalledRefund(id).\n"
	out += "7. Spectate any match at match/<id>, and see a player's record at player/<address>.\n\n"
	out += "No admin, no fees, no house cut. Stakes sit in the realm and can only go to the winner, or back to the players on a cancel/refund.\n"
	return out
}

// renderMatch is the spectator view: one match, throw by throw.
func renderMatch(id int) string {
	m := getMatch(id)
	if m == nil {
		return "# Tavern Darts\n\nNo such match.\n"
	}
	out := ufmt.Sprintf("# Match #%d\n\n", m.ID)
	out += ufmt.Sprintf("Status: %s. %s.\n\n", statusWord(m), stakeNote(m))
	if m.RematchOf != 0 {
		out += ufmt.Sprintf("Rematch of match #%d.\n\n", m.RematchOf)
	}
	p2 := "waiting for a challenger"
	if len(m.Player2) != 0 {
		p2 = sanitize.InlineText(displayName(m.Player2))
	} else if len(m.Invited) != 0 {
		p2 = ufmt.Sprintf("waiting for %s", sanitize.InlineText(displayName(m.Invited)))
	}
	out += ufmt.Sprintf("%s %d - %d %s\n\n",
		sanitize.InlineText(displayName(m.Player1)), m.Score1, m.Score2, p2)
	if m.Status == StatusActive {
		turnName := displayName(m.Player1)
		if m.Turn == 1 {
			turnName = displayName(m.Player2)
		}
		out += ufmt.Sprintf("Turn: %s, darts left: %d.\n\n", sanitize.InlineText(turnName), m.DartsLeft)
	}
	if m.Status == StatusFinished {
		out += ufmt.Sprintf("Winner: %s", sanitize.InlineText(displayName(m.Winner)))
		if m.Stake > 0 {
			out += ufmt.Sprintf(", pot %s", formatGNOT(2*m.Stake))
		}
		out += ".\n\n"
	}
	out += "## Throws\n\n"
	if len(m.History) == 0 {
		out += "No darts thrown yet.\n"
	}
	for i, th := range m.History {
		out += ufmt.Sprintf("%d. %s aimed %d, scored %d (%d - %d)\n",
			i+1, sanitize.InlineText(displayName(th.Player)), th.Target, th.Points, th.Score1, th.Score2)
	}
	if m.Throws > len(m.History) {
		out += ufmt.Sprintf("... log capped at %d of %d throws.\n", len(m.History), m.Throws)
	}
	return out
}

// renderPlayer is a player's profile: stats, head-to-head records, and
// their recent matches. The address segment is only ever compared against
// registered players, never echoed unsanitized.
func renderPlayer(addrStr string) string {
	var p *Player
	for _, cand := range players {
		if cand.Addr.String() == addrStr {
			p = cand
			break
		}
	}
	if p == nil {
		return "# Tavern Darts\n\nNo such player yet. Play a match or SetName first.\n"
	}
	out := ufmt.Sprintf("# %s\n\n", sanitize.InlineText(displayName(p.Addr)))
	out += ufmt.Sprintf("Address: %s\n\n", sanitize.InlineText(p.Addr.String()))
	out += ufmt.Sprintf("- Wins: %d of %d finished matches\n", p.Wins, p.Played)
	out += ufmt.Sprintf("- Points: %d, best single-match score: %d\n", p.Points, p.BestScore)
	out += ufmt.Sprintf("- Win streak: %d (best %d)\n", p.Streak, p.BestStreak)
	out += ufmt.Sprintf("- Bullseyes: %d\n", p.Bullseyes)
	if p.PotWon > 0 {
		out += ufmt.Sprintf("- Wager pots won: %s\n", formatGNOT(p.PotWon))
	}
	out += "\n## Head to head\n\n"
	// Opponents from finished matches, in first-met order, deduplicated.
	var opponents []address
	for _, m := range matches {
		if m.Status != StatusFinished {
			continue
		}
		var opp address
		if m.Player1 == p.Addr {
			opp = m.Player2
		} else if m.Player2 == p.Addr {
			opp = m.Player1
		} else {
			continue
		}
		seen := false
		for _, o := range opponents {
			if o == opp {
				seen = true
				break
			}
		}
		if !seen {
			opponents = append(opponents, opp)
		}
	}
	if len(opponents) == 0 {
		out += "No finished matches yet.\n"
	}
	for _, opp := range opponents {
		wa, wb := headToHead(p.Addr, opp)
		out += ufmt.Sprintf("- vs %s: %d - %d\n", sanitize.InlineText(displayName(opp)), wa, wb)
	}
	out += "\n## Recent matches\n\n"
	shown := 0
	for i := len(matches) - 1; i >= 0 && shown < 10; i-- {
		m := matches[i]
		if m.Player1 != p.Addr && m.Player2 != p.Addr {
			continue
		}
		shown++
		out += ufmt.Sprintf("- Match #%d (%s, %s): %s %d - %d %s\n",
			m.ID, statusWord(m), stakeNote(m),
			sanitize.InlineText(displayName(m.Player1)), m.Score1, m.Score2,
			sanitize.InlineText(displayName(m.Player2)))
	}
	if shown == 0 {
		out += "None yet.\n"
	}
	return out
}

// loserOf returns the losing player of a finished match.
func loserOf(m *Match) address {
	if m.Winner == m.Player1 {
		return m.Player2
	}
	return m.Player1
}
