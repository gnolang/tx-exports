// Package questboard is an on-chain quest board with GNOT escrow.
//
// Flow:
//  1. A poster calls PostQuest with ugnot attached (-send). The coins are
//     escrowed by the realm and the quest appears on the board.
//  2. Any other user claims the quest (one claimer at a time).
//  3. The claimer does the work off-chain and submits proof (a link or text).
//  4. The poster approves -> escrow is paid to the claimer and the
//     leaderboard is updated. The poster may instead reject, which returns
//     the quest to the open board for another claimer.
//  5. If the poster stays silent for ReviewPeriod after proof submission,
//     the claimer can escalate and collect the escrow (silence = acceptance).
//  6. While a quest is unclaimed, the poster can cancel it for a full refund.
//
// All amounts are int64 ugnot (1 GNOT = 1,000,000 ugnot). No floats touch money.
package questboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// ReviewPeriod is how long a poster has to approve or reject submitted
// proof before the claimer may escalate and collect the escrow.
const ReviewPeriod = 7 * 24 * time.Hour

type Status int

const (
	StatusOpen Status = iota
	StatusClaimed
	StatusProofSubmitted
	StatusCompleted
	StatusCancelled
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusProofSubmitted:
		return "proof submitted"
	case StatusCompleted:
		return "completed"
	case StatusCancelled:
		return "cancelled"
	}
	return "unknown"
}

type Quest struct {
	ID          int
	Poster      address
	Claimer     address
	Title       string
	Description string
	Reward      int64 // ugnot held in escrow
	Status      Status
	Proof       string
	ProofAt     time.Time // when proof was submitted (zero until then)
	CreatedAt   time.Time
}

type Stats struct {
	Completed int
	Earned    int64 // total ugnot earned from completed quests
}

var (
	quests  avl.Tree // quest id (string) -> *Quest
	leaders avl.Tree // address (string) -> *Stats
	counter int
)

// PostQuest creates a quest and escrows the ugnot sent with the call.
// The reward is exactly the ugnot amount attached via -send.
func PostQuest(cur realm, title, description string) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	require(title != "", "title is required")
	require(len(title) <= 120, "title too long (max 120 chars)")
	require(len(description) <= 2000, "description too long (max 2000 chars)")

	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == "ugnot", "send ugnot as the quest reward")
	reward := sent[0].Amount
	require(reward > 0, "reward must be positive")

	counter++
	q := &Quest{
		ID:          counter,
		Poster:      cur.Previous().Address(),
		Title:       title,
		Description: description,
		Reward:      reward,
		Status:      StatusOpen,
		CreatedAt:   time.Now(),
	}
	quests.Set(strconv.Itoa(q.ID), q)
	chain.Emit("QuestPosted",
		"id", strconv.Itoa(q.ID),
		"poster", q.Poster.String(),
		"reward", strconv.FormatInt(reward, 10))
	return q.ID
}

// ClaimQuest claims an open quest. The poster cannot claim their own quest.
func ClaimQuest(cur realm, id int) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	require(q.Status == StatusOpen, "quest is not open")
	require(caller != q.Poster, "poster cannot claim their own quest")
	q.Claimer = caller
	q.Status = StatusClaimed
	chain.Emit("QuestClaimed", "id", strconv.Itoa(id), "claimer", caller.String())
}

// SubmitProof records proof of work (a link or text) from the claimer.
func SubmitProof(cur realm, id int, proof string) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	require(q.Status == StatusClaimed, "quest is not in claimed state")
	require(caller == q.Claimer, "only the claimer can submit proof")
	require(proof != "", "proof is required")
	require(len(proof) <= 2000, "proof too long (max 2000 chars)")
	q.Proof = proof
	q.ProofAt = time.Now()
	q.Status = StatusProofSubmitted
	chain.Emit("ProofSubmitted", "id", strconv.Itoa(id), "claimer", caller.String())
}

// ApproveQuest pays the escrow to the claimer. Poster only.
func ApproveQuest(cur realm, id int) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	require(caller == q.Poster, "only the poster can approve")
	require(q.Status == StatusProofSubmitted, "no proof awaiting review")
	payout(cur, q)
	chain.Emit("QuestApproved", "id", strconv.Itoa(id), "claimer", q.Claimer.String())
}

// RejectQuest returns the quest to the open board. Poster only.
func RejectQuest(cur realm, id int) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	require(caller == q.Poster, "only the poster can reject")
	require(q.Status == StatusProofSubmitted, "no proof awaiting review")
	rejected := q.Claimer
	q.Claimer = ""
	q.Proof = ""
	q.ProofAt = time.Time{}
	q.Status = StatusOpen
	chain.Emit("QuestRejected", "id", strconv.Itoa(id), "claimer", rejected.String())
}

// CancelQuest refunds the escrow to the poster. Poster only, unclaimed quests only.
func CancelQuest(cur realm, id int) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	require(caller == q.Poster, "only the poster can cancel")
	require(q.Status == StatusOpen, "only an unclaimed quest can be cancelled")
	q.Status = StatusCancelled
	pay(cur, q.Poster, q.Reward)
	chain.Emit("QuestCancelled", "id", strconv.Itoa(id), "poster", caller.String())
}

// EscalateQuest lets the claimer collect the escrow when the poster has
// not reviewed the proof within ReviewPeriod.
func EscalateQuest(cur realm, id int) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	require(caller == q.Claimer, "only the claimer can escalate")
	require(q.Status == StatusProofSubmitted, "no proof awaiting review")
	require(!time.Now().Before(q.ProofAt.Add(ReviewPeriod)), "review period has not expired yet")
	payout(cur, q)
	chain.Emit("QuestEscalated", "id", strconv.Itoa(id), "claimer", caller.String())
}

// GetQuest returns a quest by id (read-only view for clients).
func GetQuest(id int) *Quest {
	return mustGet(id)
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() int {
	return counter
}

// StatsOf returns leaderboard stats for an address (zero values if none).
func StatsOf(addr address) (completed int, earned int64) {
	v := leaders.Get(addr.String())
	if v == nil {
		return 0, 0
	}
	s := v.(*Stats)
	return s.Completed, s.Earned
}

func payout(cur realm, q *Quest) {
	q.Status = StatusCompleted
	pay(cur, q.Claimer, q.Reward)
	recordWin(q.Claimer, q.Reward)
}

func pay(cur realm, to address, amount int64) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func recordWin(addr address, amount int64) {
	key := addr.String()
	v := leaders.Get(key)
	var s *Stats
	if v == nil {
		s = &Stats{}
		leaders.Set(key, s)
	} else {
		s = v.(*Stats)
	}
	s.Completed++
	s.Earned += amount
}

func mustGet(id int) *Quest {
	v := quests.Get(strconv.Itoa(id))
	if v == nil {
		panic(ufmt.Sprintf("unknown quest ID %d", id))
	}
	return v.(*Quest)
}

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}
