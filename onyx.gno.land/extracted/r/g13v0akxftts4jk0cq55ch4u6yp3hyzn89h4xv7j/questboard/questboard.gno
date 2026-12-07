// Package questboard is the Tavern Quest Board realm.
//
// A single-realm on-chain quest board for the Gnome Tavern Hackathon
// (DoraHacks x Gno.land):
//
//	PostQuest (anyone) -> ClaimQuest (anyone but the poster)
//	-> CompleteQuest (poster only)
//
// All state lives in this realm. The reward on a quest is a free-text
// note only -- this realm never escrows, holds, or transfers funds.
package questboard

import (
	"chain"
	"strconv"
	"strings"
)

// QuestStatus is the state of a quest. The only transitions are
// Open -> Claimed -> Completed; Completed is terminal.
type QuestStatus int

const (
	StatusOpen QuestStatus = iota
	StatusClaimed
	StatusCompleted
)

func (s QuestStatus) String() string {
	switch s {
	case StatusOpen:
		return "Open"
	case StatusClaimed:
		return "Claimed"
	case StatusCompleted:
		return "Completed"
	}
	return "Unknown"
}

// Quest is one quest pinned to the board.
type Quest struct {
	ID          int
	Title       string
	Description string
	Reward      string // free-text reward note, NOT a payment
	Poster      address
	Claimer     address // zero address while the quest is Open
	Status      QuestStatus
}

var (
	quests []*Quest // posting order is the board's display order
	nextID = 1      // quest IDs start at 1 and are never reused
)

func findQuest(id int) *Quest {
	for _, q := range quests {
		if q.ID == id {
			return q
		}
	}
	return nil
}

// --- internal logic (caller passed explicitly, so it is unit-testable) ---

func postQuest(poster address, title, description, reward string) int {
	if strings.TrimSpace(title) == "" {
		panic("title must not be empty")
	}
	if strings.TrimSpace(description) == "" {
		panic("description must not be empty")
	}
	q := &Quest{
		ID:          nextID,
		Title:       title,
		Description: description,
		Reward:      reward,
		Poster:      poster,
		Status:      StatusOpen,
	}
	quests = append(quests, q)
	nextID++
	chain.Emit("QuestPosted", "id", strconv.Itoa(q.ID), "poster", poster.String())
	return q.ID
}

func claimQuest(caller address, id int) {
	q := findQuest(id)
	if q == nil {
		panic("quest not found")
	}
	if q.Status != StatusOpen {
		panic("quest is not open")
	}
	if caller == q.Poster {
		panic("poster cannot claim their own quest")
	}
	q.Claimer = caller
	q.Status = StatusClaimed
	chain.Emit("QuestClaimed", "id", strconv.Itoa(q.ID), "claimer", caller.String())
}

func completeQuest(caller address, id int) {
	q := findQuest(id)
	if q == nil {
		panic("quest not found")
	}
	if caller != q.Poster {
		panic("only the poster can complete a quest")
	}
	if q.Status != StatusClaimed {
		panic("quest is not claimed")
	}
	q.Status = StatusCompleted
	chain.Emit("QuestCompleted", "id", strconv.Itoa(q.ID), "poster", caller.String())
}

// --- public realm functions (cross) ---

// PostQuest pins a new quest to the board and returns its ID.
func PostQuest(cur realm, title, description, reward string) int {
	return postQuest(cur.Previous().Address(), title, description, reward)
}

// ClaimQuest claims an open quest for the caller. The poster cannot
// claim their own quest.
func ClaimQuest(cur realm, id int) {
	claimQuest(cur.Previous().Address(), id)
}

// CompleteQuest marks a claimed quest complete. Only the poster can
// call it, and only on a quest that has been claimed.
func CompleteQuest(cur realm, id int) {
	completeQuest(cur.Previous().Address(), id)
}

// --- read-only getters ---

// GetQuest returns a one-line summary of a quest, or an empty string
// if no quest has that ID.
func GetQuest(id int) string {
	q := findQuest(id)
	if q == nil {
		return ""
	}
	return "#" + strconv.Itoa(q.ID) + " " + q.Title +
		" [" + q.Status.String() + "]" +
		" poster=" + q.Poster.String() +
		" claimer=" + q.Claimer.String() +
		" reward=" + q.Reward
}

// GetCounts returns total, open, claimed and completed quest counts,
// derived from the quest list itself (no separate counters to drift).
func GetCounts() (total, open, claimed, completed int) {
	for _, q := range quests {
		total++
		switch q.Status {
		case StatusOpen:
			open++
		case StatusClaimed:
			claimed++
		case StatusCompleted:
			completed++
		}
	}
	return
}
