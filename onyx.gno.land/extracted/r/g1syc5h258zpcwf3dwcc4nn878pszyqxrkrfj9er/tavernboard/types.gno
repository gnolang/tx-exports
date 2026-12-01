// Package tavernboard is a quest/bounty board on Gno.land.
//
// Travellers post quests with a reward in ugnot, held in escrow by this
// realm. Another traveller claims a quest, does the work, and the poster
// releases the reward. If the quest is cancelled while still open, the
// reward returns to the poster. No reward can leave the realm except
// through CompleteQuest (to the claimer) or CancelQuest (back to the
// poster).
package tavernboard

import (
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// QuestStatus describes where a quest is in its lifecycle.
type QuestStatus int

const (
	StatusOpen QuestStatus = iota
	StatusClaimed
	StatusDone
	StatusCancelled
)

// String returns a short human-readable status label.
func (s QuestStatus) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusDone:
		return "done"
	case StatusCancelled:
		return "cancelled"
	default:
		return "unknown"
	}
}

// Quest is one bounty posted on the board. The reward is held in escrow
// by the realm from PostQuest until it is paid out (CompleteQuest) or
// refunded (CancelQuest).
type Quest struct {
	id          int
	title       string
	description string
	poster      address
	claimer     address
	reward      int64 // ugnot, escrowed by the realm
	status      QuestStatus
	createdAt   time.Time
	claimedAt   time.Time
	completedAt time.Time
}

// ID returns the quest number.
func (q Quest) ID() int { return q.id }

// Title returns the quest title.
func (q Quest) Title() string { return q.title }

// Description returns the quest description.
func (q Quest) Description() string { return q.description }

// Poster returns the address that posted the quest.
func (q Quest) Poster() address { return q.poster }

// Claimer returns the address that claimed the quest (empty if unclaimed).
func (q Quest) Claimer() address { return q.claimer }

// Reward returns the escrowed reward in ugnot.
func (q Quest) Reward() int64 { return q.reward }

// Status returns the quest lifecycle status.
func (q Quest) Status() QuestStatus { return q.status }

// CreatedAt returns when the quest was posted (block time).
func (q Quest) CreatedAt() time.Time { return q.createdAt }

// String renders one quest as Markdown. User-supplied text is sanitized
// so it cannot break out of its markdown slot.
func (q Quest) String() string {
	out := ufmt.Sprintf("### #%d — %s\n\n", q.id, sanitize.InlineText(q.title))
	out += ufmt.Sprintf("**Reward:** %d ugnot · **Status:** %s · **Poster:** `%s`\n\n",
		q.reward, q.status, q.poster)
	if q.claimer != emptyAddr {
		out += ufmt.Sprintf("**Claimed by:** `%s`\n\n", q.claimer)
	}
	out += ufmt.Sprintf("_Posted %s_\n\n", q.createdAt.Format("02 Jan 2006, 15:04"))
	out += sanitize.Block(q.description) + "\n\n"
	out += "---\n\n"
	return out
}
