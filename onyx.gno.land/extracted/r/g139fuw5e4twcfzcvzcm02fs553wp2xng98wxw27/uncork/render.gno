package uncork

// render.gno builds the Markdown pages shown by gnoweb.
//
//   /r/<namespace>/uncork            home: raffles + leaderboard
//   /r/<namespace>/uncork:<id>       one raffle (also accepts raffle/<id>)

import (
	"strconv"
	"strings"

	"gno.land/p/g139fuw5e4twcfzcvzcm02fs553wp2xng98wxw27/commitreveal"
)

// Render is called by gnoweb to display the realm.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome(height())
	}
	id, err := strconv.Atoi(strings.TrimPrefix(path, "raffle/"))
	if err != nil {
		return "# Not found\n\nThere is no such page.\n"
	}
	rf, err := getRaffle(id)
	if err != nil {
		return "# Not found\n\nThere is no raffle with that number.\n"
	}
	return renderRaffle(rf, height())
}

func renderHome(now int64) string {
	base := "/" + strings.TrimPrefix(selfPath(), "gno.land/")
	out := "# Uncork 🍺\n\n"
	out += "**Provably fair raffles for the tavern.** Seal your secret, then uncork it. "
	out += "The winner comes from everyone's secrets together, so nobody can rig it.\n\n"
	out += "Current block: " + strconv.FormatInt(now, 10) + "\n\n"

	out += "## Raffles\n\n"
	if len(raffles) == 0 {
		out += "No raffles yet. Be the first to call `CreateRaffle`.\n\n"
	} else {
		shown := 0
		for i := len(raffles) - 1; i >= 0 && shown < 20; i-- {
			rf := raffles[i]
			out += "- [#" + strconv.Itoa(rf.ID) + " " + esc(rf.Title) + "](" + base + ":" + strconv.Itoa(rf.ID) + ") - "
			out += phaseLabel(rf, now) + ", " + strconv.Itoa(len(rf.Committed)) + " joined\n"
			shown++
		}
		out += "\n"
	}

	top := topPlayers(10)
	if len(top) > 0 {
		out += "## Tavern leaderboard\n\n"
		out += "| Player | Wins | Joined | Revealed | No-shows |\n|---|---|---|---|---|\n"
		for _, p := range top {
			s := stats[p]
			out += "| `" + short(p) + "` | " + strconv.Itoa(s.Wins) + " | " + strconv.Itoa(s.Played) + " | " +
				strconv.Itoa(s.Reveals) + " | " + strconv.Itoa(s.Forfeits) + " |\n"
		}
		out += "\n"
	}

	out += "## How it works\n\n"
	out += "1. **Commit:** pick a long random secret and submit its sealed hash (`ComputeCommitment`).\n"
	out += "2. **Reveal:** after the commit window closes, uncork your secret.\n"
	out += "3. **Finalize:** anyone can close the raffle. The winner is derived from all revealed secrets.\n\n"
	out += "Players who commit but never reveal are recorded as no-shows.\n"
	return out
}

func renderRaffle(rf *Raffle, now int64) string {
	out := "# Raffle #" + strconv.Itoa(rf.ID) + ": " + esc(rf.Title) + "\n\n"
	out += "Opened by `" + short(rf.Creator) + "` at block " + strconv.FormatInt(rf.CreatedAt, 10) + "\n\n"
	out += "Status: **" + phaseLabel(rf, now) + "**"
	if t := timing(rf, now); t != "" {
		out += " (" + t + ")"
	}
	out += "\n\n"

	out += "| | |\n|---|---|\n"
	out += "| Commit until block | " + strconv.FormatInt(rf.Round.CommitEnd(), 10) + " |\n"
	out += "| Reveal until block | " + strconv.FormatInt(rf.Round.RevealEnd(), 10) + " |\n"
	out += "| Reveals needed | " + strconv.Itoa(rf.Round.MinReveals()) + " |\n"
	out += "| Joined | " + strconv.Itoa(len(rf.Committed)) + " |\n"
	out += "| Revealed | " + strconv.Itoa(rf.Round.RevealCount()) + " |\n\n"

	out += "## Result\n\n"
	switch {
	case rf.Aborted:
		out += "No winner: fewer than " + strconv.Itoa(rf.Round.MinReveals()) + " players revealed. Players who did not reveal are marked below.\n\n"
	case rf.Done:
		out += "Winner: `" + rf.Winner + "`\n\n"
		out += "Seed: `" + rf.Seed + "`\n\n"
	default:
		out += "Not decided yet. The winner appears once the raffle is finalized.\n\n"
	}

	if len(rf.Committed) > 0 {
		out += "## Players\n\n| Player | Commitment | Status |\n|---|---|---|\n"
		for _, p := range rf.Committed {
			c, _ := rf.Round.Commitment(p)
			out += "| `" + short(p) + "` | `" + short(c) + "` | " + playerStatus(rf, p) + " |\n"
		}
		out += "\n"
	}

	if rf.Done && !rf.Aborted {
		out += "## Verify it yourself\n\n"
		out += "Every revealed secret can be read with the `Secret(id, player)` query. "
		out += "The seed is the SHA-256 of the round id and all revealed secrets in join order, "
		out += "as defined in the `commitreveal` package. The winner is the player at the index "
		out += "drawn from that seed among the players who revealed.\n\n"
	}

	if !rf.Done {
		out += "## Join\n\n"
		out += "Realm: `" + selfPath() + "`  \n"
		out += "Raffle number: `" + strconv.Itoa(rf.ID) + "`  \n"
		out += "Commit with `Commit(id, commitment)`, reveal with `Reveal(id, secret)`, close with `Finalize(id)`.\n"
	}
	return out
}

// ---- helpers ----

func phaseLabel(rf *Raffle, now int64) string {
	switch {
	case rf.Aborted:
		return "aborted (not enough reveals)"
	case rf.Done:
		return "finished"
	}
	p := rf.Round.Phase(now)
	if p == commitreveal.PhaseClosed {
		return "waiting to be finalized"
	}
	return p.String() + " phase"
}

func timing(rf *Raffle, now int64) string {
	if rf.Done {
		return ""
	}
	switch rf.Round.Phase(now) {
	case commitreveal.PhaseCommit:
		return strconv.FormatInt(rf.Round.CommitEnd()-now, 10) + " blocks left to commit"
	case commitreveal.PhaseReveal:
		return strconv.FormatInt(rf.Round.RevealEnd()-now, 10) + " blocks left to reveal"
	}
	return ""
}

func playerStatus(rf *Raffle, p string) string {
	if rf.Round.HasRevealed(p) {
		if rf.Done && p == rf.Winner {
			return "🏆 winner"
		}
		return "✅ revealed"
	}
	if rf.Done {
		return "❌ no-show"
	}
	return "⏳ waiting"
}

// short shortens long strings (addresses, hashes) for display.
func short(s string) string {
	if len(s) <= 16 {
		return s
	}
	return s[:10] + "…" + s[len(s)-4:]
}

// esc makes user-provided text safe to drop into Markdown by removing
// characters that could create links, images, HTML, tables or headings.
func esc(s string) string {
	out := ""
	for _, r := range s {
		switch r {
		case '\n', '\r', '\t':
			out += " "
		case '[', ']', '(', ')', '<', '>', '`', '*', '_', '|', '#', '!', '\\', '~', '&':
			// dropped
		default:
			out += string(r)
		}
	}
	return out
}

func topPlayers(n int) []string {
	list := make([]string, len(players))
	copy(list, players)
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && better(list[j], list[j-1]); j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
	if len(list) > n {
		list = list[:n]
	}
	return list
}

func better(a, b string) bool {
	sa, sb := stats[a], stats[b]
	if sa.Wins != sb.Wins {
		return sa.Wins > sb.Wins
	}
	return sa.Reveals > sb.Reveals
}
