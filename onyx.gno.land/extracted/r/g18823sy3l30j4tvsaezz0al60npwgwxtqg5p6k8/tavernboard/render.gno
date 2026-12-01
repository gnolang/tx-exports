package tavernboard

import (
	"strconv"
	"strings"
	"time"

	questboard "gno.land/p/g18823sy3l30j4tvsaezz0al60npwgwxtqg5p6k8/tavernboard"
)

// Render serves the board UI on gnoweb. Pages:
//   - "" (board home): counts + open quests + how to play
//   - "quest/<id>": one quest in detail
//   - "leaderboard": top quest-completers
//   - "help": the full how-to-play
func Render(path string) string {
	path = strings.Trim(path, ":/")
	parts := strings.Split(path, "/")
	switch {
	case path == "" || path == "board":
		return renderBoard()
	case parts[0] == "quest" && len(parts) == 2:
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return "# Tavern Quest Board\n\nBad quest id: " + parts[1] + "\n\n[Back to the board](:board)\n"
		}
		return renderQuest(int64(id))
	case path == "leaderboard":
		return renderLeaderboard()
	case path == "help":
		return renderHelp()
	default:
		return "# Tavern Quest Board\n\nUnknown page: " + path + "\n\n[Back to the board](:board)\n"
	}
}

// itoa renders an int64 in base 10.
func itoa(n int64) string {
	return strconv.FormatInt(n, 10)
}

// plural picks the singular form when n == 1.
func plural(n int64, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func fmtTime(unix int64) string {
	if unix == 0 {
		return "-"
	}
	return time.Unix(unix, 0).Format("2006-01-02 15:04 UTC")
}

func renderBoard() string {
	c := BoardCounts()
	s := "# 🍺 Tavern Quest Board\n\n"
	s += "Post a quest, stake a GNOT reward, and a traveller will do the work. "
	s += "Every reward is held in escrow by this realm until the poster confirms the work is done.\n\n"
	s += "**Board:** " + itoa(c.Total) + " " + plural(c.Total, "quest", "quests") + " · " + itoa(c.Open) + " open · " + itoa(c.Claimed) + " claimed · " + itoa(c.Done) + " done · " + itoa(c.Cancelled) + " cancelled · **" + questboard.FormatGNOT(RealmBalance()) + " in escrow**\n\n"
	s += "[Leaderboard](:leaderboard) · [How to play](:help)\n\n"
	s += "## Open quests\n\n"
	open := OpenQuests()
	if len(open) == 0 {
		s += "_No open quests right now — post the first one from the tavern door._\n"
	} else {
		s += "| # | Quest | Reward | Poster |\n|---|---|---|---|\n"
		for _, q := range open {
			s += "| [" + itoa(q.ID) + "](:quest/" + itoa(q.ID) + ") | " + questboard.EscapeInline(q.Title) + " | " + questboard.FormatGNOT(q.Reward) + " | " + shortAddr(q.Poster) + " |\n"
		}
	}
	s += "\n## All quests\n\n"
	all := ListQuests()
	if len(all) == 0 {
		s += "_The board is empty._\n"
	} else {
		s += "| # | Quest | Reward | Status | Claimer |\n|---|---|---|---|---|\n"
		for _, q := range all {
			claimer := "-"
			if q.Claimer != "" {
				claimer = shortAddr(q.Claimer)
			}
			s += "| [" + itoa(q.ID) + "](:quest/" + itoa(q.ID) + ") | " + questboard.EscapeInline(q.Title) + " | " + questboard.FormatGNOT(q.Reward) + " | " + questboard.StatusString(q.Status) + " | " + claimer + " |\n"
		}
	}
	return s
}

func renderQuest(id int64) string {
	q, err := board.Get(id)
	if err != nil {
		return "# Tavern Quest Board\n\nQuest #" + strconv.FormatInt(id, 10) + " does not exist.\n\n[Back to the board](:board)\n"
	}
	s := "# Quest #" + itoa(q.ID) + ": " + questboard.EscapeInline(q.Title) + "\n\n"
	s += "**Status:** " + questboard.StatusString(q.Status) + " · **Reward:** " + questboard.FormatGNOT(q.Reward) + " · **Posted:** " + fmtTime(q.CreatedAt) + "\n\n"
	s += "**Poster:** `" + q.Poster.String() + "`\n\n"
	if q.Claimer != "" {
		s += "**Claimer:** `" + q.Claimer.String() + "`\n\n"
	}
	if q.CompletedAt != 0 {
		s += "**Completed:** " + fmtTime(q.CompletedAt) + "\n\n"
	}
	s += "## What needs doing\n\n" + questboard.EscapeBlock(q.Description) + "\n\n"
	s += "---\n\n[Back to the board](:board) · [Leaderboard](:leaderboard) · [How to play](:help)\n"
	return s
}

func renderLeaderboard() string {
	s := "# 🏆 Tavern Leaderboard\n\n"
	s += "Ranked by quests completed, then GNOT earned.\n\n"
	lb := Leaderboard()
	if len(lb) == 0 {
		s += "_Nobody has completed a quest yet. Be the first legend of the tavern._\n"
	} else {
		s += "| Rank | Traveller | Quests done | Earned |\n|---|---|---|---|\n"
		for i, sc := range lb {
			s += "| " + itoa(int64(i+1)) + " | " + shortAddr(sc.Address) + " | " + itoa(sc.Completed) + " | " + questboard.FormatGNOT(sc.Earned) + " |\n"
		}
	}
	s += "\n[Back to the board](:board)\n"
	return s
}

func renderHelp() string {
	realmPath := "gno.land/r/g18823sy3l30j4tvsaezz0al60npwgwxtqg5p6k8/tavernboard"
	remote := "https://rpc.onyx.testnets.gno.land:443"
	s := "# How to play\n\n"
	s += "## 1. Post a quest\n"
	s += "Stake a reward in GNOT (1-1,000,000). The realm holds it in escrow.\n\n"
	s += "```\n"
	s += "gnokey maketx call -pkgpath " + realmPath + " \\\n"
	s += "  -func PostQuest -args \"Fetch moonwater\" \"Bring 3 vials from the Moonwell\" \\\n"
	s += "  --send 2000000ugnot -gas-fee 1000000ugnot -gas-wanted 10000000 \\\n"
	s += "  -chainid onyx-1 -remote " + remote + " <your-key>\n"
	s += "```\n\n"
	s += "## 2. Claim a quest\n"
	s += "Take an open quest. You cannot claim your own.\n\n"
	s += "```\n"
	s += "gnokey maketx call -pkgpath " + realmPath + " \\\n"
	s += "  -func ClaimQuest -args 1 \\\n"
	s += "  -gas-fee 1000000ugnot -gas-wanted 10000000 \\\n"
	s += "  -chainid onyx-1 -remote " + remote + " <your-key>\n"
	s += "```\n\n"
	s += "## 3. Finish and get paid\n"
	s += "Do the work, then the poster confirms with CompleteQuest and the\n"
	s += "realm pays the escrowed reward to you. Changed your mind? UnclaimQuest\n"
	s += "releases the quest. The poster can CancelQuest an open quest for a\n"
	s += "full refund.\n\n"
	s += "## Rules\n"
	s += "- Reward: 1-1,000,000 GNOT, escrowed on posting.\n"
	s += "- One claimer per quest; the poster can never claim their own.\n"
	s += "- Only the poster can confirm completion or cancel.\n"
	s += "- All calls are direct: no other realm can spend your escrow.\n\n"
	s += "[Back to the board](:board) - [Leaderboard](:leaderboard)\n"
	return s
}
