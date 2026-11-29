// Render is the gnoweb UI for the tavern: the realm page itself is the
// demo surface, so no separate frontend is required to play.
//
// Routes:
//   ""            -> home: how to play, open duels, recent results, top players
//   "duels"       -> all open + active duels (newest first)
//   "leaderboard" -> scoreboard, most wins first
//   "duel/<id>"   -> detail of one duel
//
// Only addresses, numbers and fixed status strings are ever printed.
// The realm takes no free-text input anywhere, so there is nothing
// attacker-controlled to sanitize into the output.
package tavern_dice

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

func Render(path string) string {
	switch {
	case path == "" || path == "/":
		return renderHome()
	case path == "duels":
		return renderDuelList()
	case path == "leaderboard":
		return renderLeaderboard()
	case strings.HasPrefix(path, "duel/"):
		return renderDuelDetail(strings.TrimPrefix(path, "duel/"))
	default:
		return "# Tavern Dice Duel\n\nUnknown page. Try the [home](/), [duels](/duels) or [leaderboard](/leaderboard)."
	}
}

func renderHome() string {
	out := "# 🎲 Tavern Dice Duel\n\n"
	out += "Challenge a friend to a dice duel. Winner takes the whole pot — the tavern takes no cut.\n\n"
	out += "## How to play\n\n"
	out += "1. **CreateDuel(opponent, stake)** — send exactly `stake` ugnot with the call.\n"
	out += "2. **AcceptDuel(id)** — the opponent sends the same stake.\n"
	out += "3. **Roll(id)** — each duelist rolls one die (1-6). Higher roll takes the pot (2x stake).\n"
	out += "4. Tie? Both stakes are refunded. Duel expires after 14,400 blocks? Call **RefundExpired(id)**.\n"
	out += "5. Changed your mind before anyone accepts? **CancelDuel(id)** refunds you.\n\n"
	out += ufmt.Sprintf("**Duels so far:** %d · **Total staked:** %d ugnot\n\n", nextDuel, totalDueled)
	out += "## Open duels\n\n"
	out += duelLines(statusOpen, 5)
	out += "\n## Recent finished duels\n\n"
	out += duelLines(statusFinished, 5)
	out += "\n## Top players\n\n"
	out += leaderboardLines(5)
	out += "\n---\n*Testnet only (Onyx). Test GNOT has no real-world value. Dice are pseudo-random: sha256(block height, duel, roller, nonce) — see README.*\n"
	return out
}

func renderDuelList() string {
	out := "# Duels\n\n## Open\n\n"
	out += duelLines(statusOpen, 20)
	out += "\n## Active (stakes locked, waiting for rolls)\n\n"
	out += duelLines(statusActive, 20)
	return out
}

func renderDuelDetail(idStr string) string {
	id, err := strconv.Atoi(idStr)
	if err != nil {
		return "# Duel not found\n\nThat is not a duel number."
	}
	d := duels.Get(strconv.Itoa(id))
	if d == nil {
		return "# Duel not found\n\nNo duel with that number exists yet."
	}
	duel := d.(*Duel)
	out := ufmt.Sprintf("# Duel #%d — %s\n\n", duel.ID, duel.Status)
	out += ufmt.Sprintf("- **Challenger:** %s\n", duel.Challenger.String())
	out += ufmt.Sprintf("- **Opponent:** %s\n", duel.Opponent.String())
	out += ufmt.Sprintf("- **Stake:** %d ugnot each (pot %d ugnot)\n", duel.Stake, duel.Stake*2)
	out += ufmt.Sprintf("- **Rolls:** challenger %d · opponent %d\n", duel.ChallengerRoll, duel.OpponentRoll)
	if duel.Winner != address("") {
		out += ufmt.Sprintf("- **Winner:** %s\n", duel.Winner.String())
	}
	out += ufmt.Sprintf("- **Created at height:** %d · **expires at height:** %d\n", duel.CreatedHeight, duel.ExpiresHeight)
	return out
}

func renderLeaderboard() string {
	return "# Leaderboard\n\n" + leaderboardLines(20)
}

// duelLines lists the newest `limit` duels with the given status.
func duelLines(status string, limit int) string {
	out := ""
	shown := 0
	size := duels.Size()
	duels.ReverseIterateByOffset(0, size, func(key string, value any) bool {
		if shown >= limit {
			return true // stop
		}
		d := value.(*Duel)
		if d.Status != status {
			return false // continue
		}
		shown++
		out += ufmt.Sprintf("- **#%d** %s vs %s — %d ugnot — rolls %d:%d",
			d.ID, d.Challenger.String(), d.Opponent.String(),
			d.Stake, d.ChallengerRoll, d.OpponentRoll)
		if d.Status == statusFinished && d.Winner != address("") {
			out += ufmt.Sprintf(" — winner %s", d.Winner.String())
		}
		out += "\n"
		return false
	})
	if shown == 0 {
		out = "_none_\n"
	}
	return out
}

// leaderboardLines lists the top `limit` players by wins.
func leaderboardLines(limit int) string {
	type entry struct {
		addr  string
		stats *PlayerStats
	}
	entries := []entry{}
	stats.ReverseIterateByOffset(0, stats.Size(), func(key string, value any) bool {
		entries = append(entries, entry{addr: key, stats: value.(*PlayerStats)})
		return false
	})
	// Selection sort, most wins first (player counts are small).
	for i := 0; i < len(entries); i++ {
		best := i
		for j := i + 1; j < len(entries); j++ {
			if entries[j].stats.Wins > entries[best].stats.Wins {
				best = j
			}
		}
		entries[i], entries[best] = entries[best], entries[i]
	}
	out := ""
	shown := 0
	for _, e := range entries {
		if shown >= limit {
			break
		}
		shown++
		out += ufmt.Sprintf("%d. %s — %dW / %dL / %dT · %d duels · %d ugnot staked\n",
			shown, e.addr, e.stats.Wins, e.stats.Losses, e.stats.Ties,
			e.stats.Duels, e.stats.Volume)
	}
	if shown == 0 {
		out = "_No duels finished yet. Be the first to roll._\n"
	}
	return out
}
