// Package tavernquest implements TavernQuest, a tavern bounty board for
// communities on Gno.land.
//
// A patron posts a quest (a small job) and locks a bounty in native ugnot
// inside the realm as escrow. An adventurer claims the quest, does the work
// off-chain, and submits a proof link. The patron then approves and the
// escrow pays the adventurer directly. If nobody delivers before the
// deadline, the escrow is refunded to the patron.
//
// Lifecycle:
//
//	OPEN --ClaimQuest--> CLAIMED --SubmitProof--> DELIVERED --ApproveAndPay--> PAID
//	OPEN --CancelQuest (poster)--> REFUNDED
//	OPEN|CLAIMED --deadline passes, ReclaimExpired (anyone)--> REFUNDED
//
// Only direct user calls (gnokey maketx call) can post quests, because the
// escrow is funded by the coins attached to that call.
package tavernquest

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// QuestStatus is the lifecycle state of a quest.
type QuestStatus int

const (
	StatusOpen QuestStatus = iota
	StatusClaimed
	StatusDelivered
	StatusPaid
	StatusRefunded
)

func (s QuestStatus) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusDelivered:
		return "delivered"
	case StatusPaid:
		return "paid"
	case StatusRefunded:
		return "refunded"
	default:
		return "unknown"
	}
}

// Quest is a single bounty posting with its escrowed bounty.
type Quest struct {
	id          int
	poster      address
	claimer     address // empty until claimed
	title       string
	description string
	bounty      chain.Coins // exactly one ugnot coin, held in escrow by the realm
	deadline    time.Time
	createdAt   time.Time
	status      QuestStatus
	proofURI    string // empty until delivered
}

var (
	quests  avl.Tree // id (decimal string) -> *Quest
	counter int
)

// PostQuest creates a quest and escrows the coins sent with the call as its
// bounty. The sent coins must be a single positive ugnot amount.
// deadlineHours is the number of hours from now until the quest expires.
func PostQuest(cur realm, title string, description string, deadlineHours int) int {
	// Only a direct user call can fund the escrow: unsafe.OriginSend()
	// describes coins that actually landed at this realm only when the
	// caller is a pure EOA. An intermediate realm could otherwise attach
	// a phantom send and drain the realm's balance later.
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	require(title != "", "title must not be empty")
	require(deadlineHours > 0, "deadline must be in the future")

	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == "ugnot" && sent[0].Amount > 0,
		"bounty must be a positive amount of ugnot")

	counter++
	q := &Quest{
		id:          counter,
		poster:      cur.Previous().Address(),
		title:       title,
		description: description,
		bounty:      sent,
		deadline:    time.Now().Add(time.Duration(deadlineHours) * time.Hour),
		createdAt:   time.Now(),
		status:      StatusOpen,
	}
	quests.Set(strconv.Itoa(counter), q)
	return counter
}

// ClaimQuest lets an adventurer take an open quest. The poster cannot claim
// their own quest, and a quest can have only one claimer.
func ClaimQuest(cur realm, id int) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	require(q.status == StatusOpen, "quest is not open")
	require(caller != q.poster, "poster cannot claim their own quest")
	require(!time.Now().After(q.deadline), "quest deadline has passed")

	q.claimer = caller
	q.status = StatusClaimed
}

// SubmitProof records the claimer's proof of work (a link to the delivered
// work) and moves the quest to DELIVERED, awaiting the poster's approval.
func SubmitProof(cur realm, id int, proofURI string) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	require(q.status == StatusClaimed, "quest is not claimed")
	require(caller == q.claimer, "only the claimer can submit proof")
	require(proofURI != "", "proof URI must not be empty")
	require(!time.Now().After(q.deadline), "quest deadline has passed")

	q.proofURI = proofURI
	q.status = StatusDelivered
}

// ApproveAndPay is called by the poster once they accept the delivered work.
// It releases the escrowed bounty to the claimer.
func ApproveAndPay(cur realm, id int) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	require(q.status == StatusDelivered, "quest has no delivered work to approve")
	require(caller == q.poster, "only the poster can approve")

	q.status = StatusPaid
	pay(cur, q.claimer, q.bounty)
}

// CancelQuest lets the poster withdraw an open (unclaimed) quest and take
// the escrowed bounty back.
func CancelQuest(cur realm, id int) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	require(q.status == StatusOpen, "only an open quest can be cancelled")
	require(caller == q.poster, "only the poster can cancel")

	q.status = StatusRefunded
	pay(cur, q.poster, q.bounty)
}

// ReclaimExpired refunds the escrow to the poster once the deadline has
// passed and no work was delivered (quest still OPEN or CLAIMED). Anyone
// may trigger it; the funds always go to the poster.
func ReclaimExpired(cur realm, id int) {
	q := mustGet(id)
	require(q.status == StatusOpen || q.status == StatusClaimed,
		"quest is not reclaimable")
	require(time.Now().After(q.deadline), "quest deadline has not passed")

	q.status = StatusRefunded
	pay(cur, q.poster, q.bounty)
}

// GetQuest returns the quest with the given id, or panics if it does not exist.
func GetQuest(id int) *Quest {
	return mustGet(id)
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() int {
	return counter
}

// Render draws the bounty board. With no path it lists the most recent
// quests; with a quest id as path it shows that quest's details.
func Render(path string) string {
	if path == "" {
		output := "# TavernQuest — bounty board\n\n"
		if counter == 0 {
			return output + "No quests yet. Post the first one!\n"
		}
		quests.ReverseIterateByOffset(0, quests.Size(), func(key string, value any) bool {
			q := value.(*Quest)
			output += ufmt.Sprintf("- #%d %s — %s — %s (poster %s, deadline %s)\n",
				q.id, q.title, q.bounty.String(), q.status.String(), q.poster,
				q.deadline.Format(time.RFC3339))
			return false
		})
		return output
	}
	q := quests.Get(path)
	if q == nil {
		return "404"
	}
	return q.(*Quest).String()
}

// String returns a human-readable summary of the quest.
func (q Quest) String() string {
	claimer := string(q.claimer)
	if claimer == "" {
		claimer = "-"
	}
	proof := q.proofURI
	if proof == "" {
		proof = "-"
	}
	return ufmt.Sprintf(
		"- id: %d\n- title: %s\n- description: %s\n- poster: %s\n- claimer: %s\n- bounty: %s\n- status: %s\n- deadline: %s\n- proof: %s",
		q.id, q.title, q.description, q.poster, claimer, q.bounty.String(),
		q.status.String(), q.deadline.Format(time.RFC3339), proof)
}

// pay sends coins out of the realm's escrow balance.
func pay(cur realm, to address, coins chain.Coins) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, coins)
}

func mustGet(id int) *Quest {
	q := quests.Get(strconv.Itoa(id))
	if q == nil {
		panic("unknown quest ID")
	}
	return q.(*Quest)
}

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}
