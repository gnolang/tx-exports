// Package questboard is the Gnome Tavern Quest Board: a fully on-chain
// quest board realm for gno.land, built for the Gnome Tavern Hackathon
// (DoraHacks, December 2026).
//
// Anyone can post a quest (a task with a title and a description) on the
// tavern board. Anyone else can claim an open quest, and once the work is
// done the quest can be marked complete — by the adventurer who claimed
// it, or by the patron who posted it. The board itself is the realm's
// Render() output: there is no backend and no separate frontend, the
// markdown page rendered by gnoweb *is* the quest board.
//
// Phase-1 draft: core state machine (post / claim / complete) + Render.
// Planned for phase 2: quest expiry, poster cancel, per-user quest lists,
// GNOT bounty escrow, event indexing.
package questboard

import (
	"chain"
	"strconv"
	"strings"
)

// Quest lifecycle statuses, stored on each quest and shown on the board.
const (
	StatusOpen    = "open"    // posted, waiting for an adventurer
	StatusClaimed = "claimed" // an adventurer took the quest
	StatusDone    = "done"    // work finished and marked complete
)

// Quest is a single task on the board.
type Quest struct {
	ID       uint64
	Title    string
	Desc     string
	Poster   address // who posted the quest
	Assignee address // who claimed it (zero address while open)
	Status   string  // one of the Status* constants
}

var (
	quests []*Quest
	nextID uint64 = 1
)

// PostQuest pins a new quest to the board and returns its ID.
// The caller becomes the quest's poster.
func PostQuest(cur realm, title, desc string) uint64 {
	if strings.TrimSpace(title) == "" {
		panic("questboard: title must not be empty")
	}
	q := &Quest{
		ID:     nextID,
		Title:  title,
		Desc:   desc,
		Poster: cur.Previous().Address(),
		Status: StatusOpen,
	}
	quests = append(quests, q)
	nextID++
	chain.Emit("QuestPosted", "id", strconv.FormatUint(q.ID, 10), "poster", q.Poster.String())
	return q.ID
}

// ClaimQuest assigns an open quest to the caller.
// A patron cannot claim their own quest — that would defeat the purpose
// of the board.
func ClaimQuest(cur realm, id uint64) {
	q := findQuest(id)
	if q.Status != StatusOpen {
		panic("questboard: quest " + strconv.FormatUint(id, 10) + " is not open")
	}
	caller := cur.Previous().Address()
	if caller == q.Poster {
		panic("questboard: poster cannot claim their own quest")
	}
	q.Assignee = caller
	q.Status = StatusClaimed
	chain.Emit("QuestClaimed", "id", strconv.FormatUint(q.ID, 10), "assignee", caller.String())
}

// CompleteQuest marks a claimed quest as done. Only the adventurer who
// claimed the quest, or the patron who posted it, may complete it.
func CompleteQuest(cur realm, id uint64) {
	q := findQuest(id)
	if q.Status != StatusClaimed {
		panic("questboard: quest " + strconv.FormatUint(id, 10) + " is not claimed")
	}
	caller := cur.Previous().Address()
	if caller != q.Assignee && caller != q.Poster {
		panic("questboard: only the assignee or the poster can complete this quest")
	}
	q.Status = StatusDone
	chain.Emit("QuestCompleted", "id", strconv.FormatUint(q.ID, 10), "by", caller.String())
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() int {
	return len(quests)
}

// GetQuest returns a one-line summary of a quest, e.g.
// "#3 [claimed] Fix the tavern roof — poster g1..., assignee g1...".
func GetQuest(id uint64) string {
	q := findQuest(id)
	return "#" + strconv.FormatUint(q.ID, 10) +
		" [" + q.Status + "] " + q.Title +
		" — poster " + q.Poster.String() +
		", assignee " + assigneeString(q)
}

func findQuest(id uint64) *Quest {
	for _, q := range quests {
		if q.ID == id {
			return q
		}
	}
	panic("questboard: quest " + strconv.FormatUint(id, 10) + " not found")
}

func assigneeString(q *Quest) string {
	if q.Status == StatusOpen {
		return "—"
	}
	return q.Assignee.String()
}
