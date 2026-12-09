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
// Phase 2 (done 2026-12-09): GNOT bounty escrow — a poster can lock GNOT
// with a quest; completing the quest pays the bounty to the assignee, and
// cancelling an open quest refunds it to the poster.
// Planned next: quest expiry, poster cancel of claimed quests, per-user
// quest lists, event indexing.
package questboard2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Quest lifecycle statuses, stored on each quest and shown on the board.
const (
	StatusOpen      = "open"      // posted, waiting for an adventurer
	StatusClaimed   = "claimed"   // an adventurer took the quest
	StatusDone      = "done"      // work finished and marked complete
	StatusCancelled = "cancelled" // poster withdrew an open quest
)

// Quest is a single task on the board.
type Quest struct {
	ID       uint64
	Title    string
	Desc     string
	Poster   address // who posted the quest
	Assignee address // who claimed it (zero address while open)
	Status   string  // one of the Status* constants
	// Bounty is the GNOT locked in escrow for this quest (empty for a
	// bounty-free quest). It stays on the quest as a public record after
	// it is paid out or refunded; the state machine guarantees each
	// bounty moves exactly once (complete pays it, cancel refunds it).
	Bounty chain.Coins
}

var (
	quests []*Quest
	nextID uint64 = 1
)

// PostQuest pins a new quest to the board and returns its ID.
// The caller becomes the quest's poster.
func PostQuest(cur realm, title, desc string) uint64 {
	return postQuest(cur, title, desc, nil)
}

// PostQuestWithBounty pins a quest with a GNOT bounty locked in escrow.
// The bounty must be sent with the call as a positive amount of ugnot
// (e.g. gnokey maketx call ... -send 100ugnot); it is held by the realm
// and paid to the assignee when the quest is completed, or refunded to
// the poster if the quest is cancelled while still open.
//
// Only a direct user call is accepted: OriginSend() describes a real
// receipt at this realm only when the caller is a pure EOA. An
// intermediate realm could attach -send to the tx but spend the envelope
// elsewhere, which would let a bounty drain the realm's pre-existing
// balance on completion. (Same guard as gno.land/r/demo/defi/atomicswap.)
func PostQuestWithBounty(cur realm, title, desc string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("questboard: bounties only accepted on a direct user call")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("questboard: bounty must be a positive amount of ugnot sent with the call")
	}
	return postQuest(cur, title, desc, sent)
}

func postQuest(cur realm, title, desc string, bounty chain.Coins) uint64 {
	if strings.TrimSpace(title) == "" {
		panic("questboard: title must not be empty")
	}
	q := &Quest{
		ID:     nextID,
		Title:  title,
		Desc:   desc,
		Poster: cur.Previous().Address(),
		Status: StatusOpen,
		Bounty: bounty,
	}
	quests = append(quests, q)
	nextID++
	chain.Emit("QuestPosted", "id", strconv.FormatUint(q.ID, 10), "poster", q.Poster.String(), "bounty", q.Bounty.String())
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
// Completing releases the escrowed bounty (if any) to the assignee —
// whoever confirms completion, the worker gets paid.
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
	releaseBounty(cur, q, q.Assignee)
}

// CancelQuest withdraws an open quest. Only the poster may cancel, and
// only while the quest is still open — once an adventurer has claimed
// it, the poster cannot pull it (and the bounty) out from under them.
// A locked bounty is refunded to the poster.
func CancelQuest(cur realm, id uint64) {
	q := findQuest(id)
	if q.Status != StatusOpen {
		panic("questboard: quest " + strconv.FormatUint(id, 10) + " is not open")
	}
	caller := cur.Previous().Address()
	if caller != q.Poster {
		panic("questboard: only the poster can cancel this quest")
	}
	q.Status = StatusCancelled
	chain.Emit("QuestCancelled", "id", strconv.FormatUint(q.ID, 10), "by", caller.String())
	releaseBounty(cur, q, q.Poster)
}

// releaseBounty pays a quest's escrowed bounty from the realm to `to`.
// No-op for bounty-free quests. Each quest's bounty moves exactly once
// because CompleteQuest requires StatusClaimed and CancelQuest requires
// StatusOpen, and both transitions happen at most once.
func releaseBounty(cur realm, q *Quest, to address) {
	if len(q.Bounty) == 0 {
		return
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, q.Bounty)
	chain.Emit("BountyPaid", "id", strconv.FormatUint(q.ID, 10), "to", to.String(), "amount", q.Bounty.String())
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() int {
	return len(quests)
}

// GetQuest returns a one-line summary of a quest, e.g.
// "#3 [claimed] Fix the tavern roof — poster g1..., assignee g1... · bounty 100ugnot".
func GetQuest(id uint64) string {
	q := findQuest(id)
	s := "#" + strconv.FormatUint(q.ID, 10) +
		" [" + q.Status + "] " + q.Title +
		" — poster " + q.Poster.String() +
		", assignee " + assigneeString(q)
	if len(q.Bounty) > 0 {
		s += " · bounty " + q.Bounty.String()
	}
	return s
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
