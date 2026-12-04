package questboard

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Render serves the gnoweb pages:
//   - ""            -> board: open quests, recent activity, leaderboard
//   - "quest/<id>"  -> quest detail with actions explained
//   - "leaderboard" -> full leaderboard
func Render(path string) string {
	switch {
	case path == "":
		return renderBoard()
	case path == "leaderboard":
		return renderLeaderboard(0)
	case strings.HasPrefix(path, "quest/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "quest/"))
		if err != nil {
			return "404: bad quest id"
		}
		v := quests.Get(strconv.Itoa(id))
		if v == nil {
			return "404: unknown quest"
		}
		return renderQuest(v.(*Quest))
	default:
		// Bare numeric path also resolves to a quest (gnoweb convenience).
		if id, err := strconv.Atoi(path); err == nil {
			v := quests.Get(strconv.Itoa(id))
			if v != nil {
				return renderQuest(v.(*Quest))
			}
		}
		return "404"
	}
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# Quest Board\n\n")
	b.WriteString("Post a quest with GNOT escrow, claim quests, submit proof, get paid on approval. ")
	b.WriteString("If a poster goes silent for 7 days after proof, the claimer can escalate and collect.\n\n")

	open := collectQuests(StatusOpen)
	b.WriteString(ufmt.Sprintf("## Open quests (%d)\n\n", len(open)))
	if len(open) == 0 {
		b.WriteString("_No open quests right now. Post the first one!_\n\n")
	}
	for _, q := range open {
		b.WriteString(ufmt.Sprintf("- [#%d %s](quest/%d) — **%s** by `%s`\n",
			q.ID, q.Title, q.ID, formatGNOT(q.Reward), shortAddr(q.Poster)))
	}

	active := append(collectQuests(StatusClaimed), collectQuests(StatusProofSubmitted)...)
	b.WriteString(ufmt.Sprintf("\n## In progress (%d)\n\n", len(active)))
	if len(active) == 0 {
		b.WriteString("_Nothing in progress._\n")
	}
	for _, q := range active {
		b.WriteString(ufmt.Sprintf("- [#%d %s](quest/%d) — %s, claimed by `%s`\n",
			q.ID, q.Title, q.ID, q.Status, shortAddr(q.Claimer)))
	}

	b.WriteString("\n")
	b.WriteString(renderLeaderboard(10))
	b.WriteString("\n## How to play\n\n")
	b.WriteString("1. **Post**: call `PostQuest(title, description)` with ugnot attached as the reward.\n")
	b.WriteString("2. **Claim**: call `ClaimQuest(id)`.\n")
	b.WriteString("3. **Prove**: call `SubmitProof(id, proof)` with a link or text.\n")
	b.WriteString("4. **Get paid**: the poster calls `ApproveQuest(id)`. Silent for 7 days? `EscalateQuest(id)`.\n")
	return b.String()
}

func renderQuest(q *Quest) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Quest #%d: %s\n\n", q.ID, q.Title))
	b.WriteString(ufmt.Sprintf("- **Status**: %s\n", q.Status))
	b.WriteString(ufmt.Sprintf("- **Reward**: %s (%d ugnot, held in escrow)\n", formatGNOT(q.Reward), q.Reward))
	b.WriteString(ufmt.Sprintf("- **Poster**: `%s`\n", q.Poster))
	if q.Claimer != "" {
		b.WriteString(ufmt.Sprintf("- **Claimer**: `%s`\n", q.Claimer))
	}
	b.WriteString(ufmt.Sprintf("- **Posted**: %s\n\n", q.CreatedAt.Format("2006-01-02 15:04 UTC")))
	b.WriteString("## Description\n\n")
	if q.Description == "" {
		b.WriteString("_No description._\n")
	} else {
		b.WriteString(q.Description + "\n")
	}
	if q.Proof != "" {
		b.WriteString(ufmt.Sprintf("\n## Proof\n\n%s\n\n_Submitted %s. Poster review deadline: %s._\n",
			q.Proof,
			q.ProofAt.Format("2006-01-02 15:04 UTC"),
			q.ProofAt.Add(ReviewPeriod).Format("2006-01-02 15:04 UTC")))
	}
	b.WriteString("\n[Back to the board](../)\n")
	return b.String()
}

func renderLeaderboard(limit int) string {
	type row struct {
		addr string
		s    *Stats
	}
	var rows []row
	leaders.Iterate("", "", func(key string, value any) bool {
		rows = append(rows, row{key, value.(*Stats)})
		return false
	})
	// Insertion sort by earned desc, then completed desc (leaderboards are small).
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0; j-- {
			a, b := rows[j-1], rows[j]
			if b.s.Earned > a.s.Earned || (b.s.Earned == a.s.Earned && b.s.Completed > a.s.Completed) {
				rows[j-1], rows[j] = b, a
			} else {
				break
			}
		}
	}
	if limit > 0 && len(rows) > limit {
		rows = rows[:limit]
	}

	var b strings.Builder
	b.WriteString("## Leaderboard\n\n")
	if len(rows) == 0 {
		b.WriteString("_No completed quests yet._\n")
		return b.String()
	}
	b.WriteString("| Rank | Hunter | Quests done | Earned |\n|---|---|---|---|\n")
	for i, r := range rows {
		b.WriteString(ufmt.Sprintf("| %d | `%s` | %d | %s |\n",
			i+1, shortAddr(address(r.addr)), r.s.Completed, formatGNOT(r.s.Earned)))
	}
	return b.String()
}

func collectQuests(status Status) []*Quest {
	var out []*Quest
	quests.Iterate("", "", func(key string, value any) bool {
		q := value.(*Quest)
		if q.Status == status {
			out = append(out, q)
		}
		return false
	})
	// Insertion sort by quest id desc (newest first).
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && out[j].ID > out[j-1].ID; j-- {
			out[j-1], out[j] = out[j], out[j-1]
		}
	}
	return out
}

func formatGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return ufmt.Sprintf("%d GNOT", whole)
	}
	return ufmt.Sprintf("%d.%06d GNOT", whole, frac)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
