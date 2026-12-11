// Package questboard implements QuestBoard: an on-chain quest/bounty board
// for the Gnome Tavern hackathon (DoraHacks x Gno.land, closes 18 Dec 2026).
//
// Flow: anyone posts a quest with a declared reward (accounting only, no coin
// custody in v1), a hunter claims it, submits a proof hash/link, and the
// poster approves or rejects. Approvals build hunter reputation on-chain.
package questboard

import (
	"strconv"
	"strings"
)

type Quest struct {
	ID      int
	Poster  address
	Title   string
	Details string
	Reward  int // declared ugnot amount, accounting only
	Hunter  address
	Proof   string
	Status  string // open, claimed, submitted, approved, rejected, cancelled
}

var (
	quests []Quest
	nextID int
	rep    = map[address]int{} // approved quests per hunter
	earned = map[address]int{} // declared ugnot approved per hunter
	posted = map[address]int{}
)

func caller(cur realm) address {
	return cur.Previous().Address()
}

// PostQuest creates a new open quest. Reward is a declared ugnot amount.
func PostQuest(cur realm, title string, details string, reward int) int {
	if strings.TrimSpace(title) == "" {
		panic("title required")
	}
	if reward < 0 {
		panic("reward must be >= 0")
	}
	nextID++
	q := Quest{ID: nextID, Poster: caller(cur), Title: title, Details: details, Reward: reward, Status: "open"}
	quests = append(quests, q)
	posted[q.Poster]++
	return q.ID
}

func find(id int) *Quest {
	for i := range quests {
		if quests[i].ID == id {
			return &quests[i]
		}
	}
	panic("quest not found")
}

// ClaimQuest assigns an open quest to the caller.
func ClaimQuest(cur realm, id int) {
	q := find(id)
	if q.Status != "open" {
		panic("quest not open")
	}
	if caller(cur) == q.Poster {
		panic("poster cannot claim own quest")
	}
	q.Hunter = caller(cur)
	q.Status = "claimed"
}

// SubmitProof records a proof hash or link for a claimed quest.
func SubmitProof(cur realm, id int, proof string) {
	q := find(id)
	if q.Status != "claimed" {
		panic("quest not claimed")
	}
	if caller(cur) != q.Hunter {
		panic("only hunter can submit proof")
	}
	if strings.TrimSpace(proof) == "" {
		panic("proof required")
	}
	q.Proof = proof
	q.Status = "submitted"
}

// ApproveQuest marks submitted work approved and credits hunter reputation.
func ApproveQuest(cur realm, id int) {
	q := find(id)
	if caller(cur) != q.Poster {
		panic("only poster can approve")
	}
	if q.Status != "submitted" {
		panic("quest not submitted")
	}
	q.Status = "approved"
	rep[q.Hunter]++
	earned[q.Hunter] += q.Reward
}

// RejectQuest sends a submitted quest back to claimed for another attempt.
func RejectQuest(cur realm, id int) {
	q := find(id)
	if caller(cur) != q.Poster {
		panic("only poster can reject")
	}
	if q.Status != "submitted" {
		panic("quest not submitted")
	}
	q.Proof = ""
	q.Status = "claimed"
}

// CancelQuest cancels an open quest (poster only).
func CancelQuest(cur realm, id int) {
	q := find(id)
	if caller(cur) != q.Poster {
		panic("only poster can cancel")
	}
	if q.Status != "open" {
		panic("only open quests can be cancelled")
	}
	q.Status = "cancelled"
}

// Render is the gnoweb home page: quest list + leaderboard.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# QuestBoard\n\nOn-chain quest board on Gno.land. Post a quest, claim it, submit proof, get approved, build reputation.\n\n")
	b.WriteString("## Quests\n\n")
	if len(quests) == 0 {
		b.WriteString("No quests yet. Post the first one with `PostQuest`.\n")
	}
	for _, q := range quests {
		b.WriteString("- **#" + strconv.Itoa(q.ID) + " " + q.Title + "** — " + q.Status +
			", reward " + strconv.Itoa(q.Reward) + " ugnot (declared)\n")
		if q.Details != "" {
			b.WriteString("  " + q.Details + "\n")
		}
		if q.Proof != "" {
			b.WriteString("  Proof: " + q.Proof + "\n")
		}
	}
	b.WriteString("\n## Hunter leaderboard\n\n")
	if len(rep) == 0 {
		b.WriteString("No approved quests yet.\n")
	}
	for hunter, n := range rep {
		b.WriteString("- `" + string(hunter) + "` — " + strconv.Itoa(n) +
			" approved, " + strconv.Itoa(earned[hunter]) + " ugnot declared earned\n")
	}
	return b.String()
}
