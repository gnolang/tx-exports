// Package questboard implements QuestBoard: an on-chain quest/bounty board
// for the Gnome Tavern hackathon (DoraHacks x Gno.land, closes 18 Dec 2026).
//
// Flow: anyone posts a quest with a declared reward (accounting only, no coin
// custody in v1), a hunter claims it, submits a proof hash/link, and the
// poster approves or rejects. Approvals build hunter reputation on-chain.
//
// Views (gnoweb Render paths):
//   ""            board: stats, all quests, sorted leaderboard, recent events
//   "open" etc.   quests filtered by status (open/claimed/submitted/
//                 approved/rejected/cancelled)
//   "leaderboard" hunters ranked by approvals, then declared earnings
//   "events"      full on-chain event log, newest first
//   "hunter/<g1>" one hunter's reputation, earnings and quest history
package questboardv2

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

// Event is one entry in the append-only on-chain activity log.
type Event struct {
	Seq     int
	Kind    string // posted, claimed, submitted, approved, rejected, cancelled
	QuestID int
	Actor   address
}

var (
	quests []Quest
	events []Event
	nextID int
	rep    = map[address]int{} // approved quests per hunter
	earned = map[address]int{} // declared ugnot approved per hunter
	posted = map[address]int{}
)

func caller(cur realm) address {
	return cur.Previous().Address()
}

func logEvent(kind string, questID int, actor address) {
	events = append(events, Event{Seq: len(events) + 1, Kind: kind, QuestID: questID, Actor: actor})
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
	logEvent("posted", q.ID, q.Poster)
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
	logEvent("claimed", q.ID, q.Hunter)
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
	logEvent("submitted", q.ID, q.Hunter)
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
	logEvent("approved", q.ID, q.Poster)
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
	logEvent("rejected", q.ID, q.Poster)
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
	logEvent("cancelled", q.ID, q.Poster)
}

// rankedHunters returns hunters sorted by approvals desc, then declared
// earnings desc, then address asc for a stable, deterministic order.
func rankedHunters() []address {
	var hs []address
	for h := range rep {
		hs = append(hs, h)
	}
	for i := 0; i < len(hs); i++ {
		for j := i + 1; j < len(hs); j++ {
			a, c := hs[i], hs[j]
			swap := rep[c] > rep[a] ||
				(rep[c] == rep[a] && earned[c] > earned[a]) ||
				(rep[c] == rep[a] && earned[c] == earned[a] && string(c) < string(a))
			if swap {
				hs[i], hs[j] = c, a
			}
		}
	}
	return hs
}

func statusCounts() (open, active, approved, totalReward int) {
	for _, q := range quests {
		switch q.Status {
		case "open":
			open++
		case "claimed", "submitted":
			active++
		case "approved":
			approved++
			totalReward += q.Reward
		}
	}
	return
}

func writeQuest(b *strings.Builder, q Quest) {
	b.WriteString("- **#" + strconv.Itoa(q.ID) + " " + q.Title + "** — " + q.Status +
		", reward " + strconv.Itoa(q.Reward) + " ugnot (declared), poster `" + string(q.Poster) + "`")
	if string(q.Hunter) != "" {
		b.WriteString(", hunter `" + string(q.Hunter) + "`")
	}
	b.WriteString("\n")
	if q.Details != "" {
		b.WriteString("  " + q.Details + "\n")
	}
	if q.Proof != "" {
		b.WriteString("  Proof: " + q.Proof + "\n")
	}
}

func writeLeaderboard(b *strings.Builder) {
	b.WriteString("## Hunter leaderboard\n\n")
	hs := rankedHunters()
	if len(hs) == 0 {
		b.WriteString("No approved quests yet.\n")
		return
	}
	for i, h := range hs {
		b.WriteString(strconv.Itoa(i+1) + ". `" + string(h) + "` — " + strconv.Itoa(rep[h]) +
			" approved, " + strconv.Itoa(earned[h]) + " ugnot declared earned\n")
	}
}

func writeEvents(b *strings.Builder, limit int) {
	b.WriteString("## Activity log\n\n")
	if len(events) == 0 {
		b.WriteString("No activity yet.\n")
		return
	}
	shown := 0
	for i := len(events) - 1; i >= 0 && (limit <= 0 || shown < limit); i-- {
		e := events[i]
		b.WriteString("- #" + strconv.Itoa(e.Seq) + " quest " + strconv.Itoa(e.QuestID) +
			" " + e.Kind + " by `" + string(e.Actor) + "`\n")
		shown++
	}
}

var validStatus = map[string]bool{
	"open": true, "claimed": true, "submitted": true,
	"approved": true, "rejected": true, "cancelled": true,
}

// Render is the gnoweb page router. See package doc for paths.
func Render(path string) string {
	path = strings.Trim(path, "/")
	var b strings.Builder
	b.WriteString("# QuestBoard\n\nOn-chain quest board on Gno.land. Post a quest, claim it, submit proof, get approved, build reputation.\n\n")

	if path == "leaderboard" {
		writeLeaderboard(&b)
		return b.String()
	}
	if path == "events" {
		writeEvents(&b, 0)
		return b.String()
	}
	if strings.HasPrefix(path, "hunter/") {
		h := address(strings.TrimPrefix(path, "hunter/"))
		b.WriteString("## Hunter `" + string(h) + "`\n\n")
		b.WriteString("- Approved: " + strconv.Itoa(rep[h]) + "\n")
		b.WriteString("- Declared earned: " + strconv.Itoa(earned[h]) + " ugnot\n")
		b.WriteString("- Quests posted: " + strconv.Itoa(posted[h]) + "\n\n")
		b.WriteString("### Quest history\n\n")
		found := false
		for _, q := range quests {
			if q.Hunter == h || q.Poster == h {
				writeQuest(&b, q)
				found = true
			}
		}
		if !found {
			b.WriteString("No quests yet for this address.\n")
		}
		return b.String()
	}
	if validStatus[path] {
		b.WriteString("## Quests — " + path + "\n\n")
		found := false
		for _, q := range quests {
			if q.Status == path {
				writeQuest(&b, q)
				found = true
			}
		}
		if !found {
			b.WriteString("No " + path + " quests.\n")
		}
		return b.String()
	}

	open, active, approved, totalReward := statusCounts()
	b.WriteString("**Stats:** " + strconv.Itoa(len(quests)) + " quests · " +
		strconv.Itoa(open) + " open · " + strconv.Itoa(active) + " in progress · " +
		strconv.Itoa(approved) + " approved · " + strconv.Itoa(totalReward) +
		" ugnot declared paid out\n\n")
	b.WriteString("Views: `open` · `claimed` · `submitted` · `approved` · `leaderboard` · `events` · `hunter/<address>`\n\n")
	b.WriteString("## Quests\n\n")
	if len(quests) == 0 {
		b.WriteString("No quests yet. Post the first one with `PostQuest`.\n")
	}
	for _, q := range quests {
		writeQuest(&b, q)
	}
	b.WriteString("\n")
	writeLeaderboard(&b)
	b.WriteString("\n")
	writeEvents(&b, 10)
	return b.String()
}
