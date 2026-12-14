// Package questradar is an on-chain bounty board for agents and humans.
//
// A poster escrows a reward in ugnot inside this realm, a worker claims the
// quest and submits a proof link, and the poster approves to release the
// escrow. Completed quests add to the worker's public reputation score.
//
// Payment safety follows the documented Gno recipe: payable entry points
// require a direct user call (cur.Previous().IsUserCall()) before reading
// unsafe.OriginSend(), because OriginSend describes the original
// transaction's coin envelope, which only equals what this realm received
// when the caller is a plain account. Non-payable entry points reject
// attached coins so nothing can get stranded in the realm.
package questradar

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

type QuestStatus int

const (
	StatusOpen QuestStatus = iota
	StatusClaimed
	StatusSubmitted
	StatusPaid
	StatusCancelled
	StatusExpired
)

func (s QuestStatus) String() string {
	switch s {
	case StatusOpen:
		return "Open"
	case StatusClaimed:
		return "Claimed"
	case StatusSubmitted:
		return "Submitted"
	case StatusPaid:
		return "Paid"
	case StatusCancelled:
		return "Cancelled"
	case StatusExpired:
		return "Expired"
	}
	return "Unknown"
}

// Quest is plain stored data only: addresses, strings, int64s, times.
type Quest struct {
	ID          int64
	Poster      address
	Title       string
	Description string
	RewardUgnot int64
	Status      QuestStatus
	Claimer     address // zero until claimed
	ProofURL    string  // set on SubmitProof, cleared on RejectProof
	CreatedAt   time.Time
	Deadline    time.Time
	Rejections  int64
}

const (
	ugnotDenom        = "ugnot"
	maxTitleLen       = 100
	maxDescriptionLen = 1000
	maxProofLen       = 500
	minRewardUgnot    = 1000 // 0.001 GNOT; keeps dust quests off the board
)

var (
	quests     avl.Tree // strconv(id) -> *Quest
	reputation avl.Tree // address string -> int64 completed quests
	nextID     int64
	paidOut    int64 // total ugnot released to workers
)

// PostQuest opens a quest and escrows the ugnot attached to the call
// (gnokey maketx call -send <reward>ugnot). The full attached amount is the
// reward; there is no separate amount parameter to disagree with it.
// deadlineUnix is the first excluded second for claiming and submitting.
// Timely proof keeps funds reserved through a 24h post-deadline review.
func PostQuest(cur realm, title string, description string, deadlineUnix int64) int64 {
	runtime.AssertOriginCall()
	reward := mustAttachedUgnot(cur)
	if reward < minRewardUgnot {
		panic("reward below minimum")
	}
	if strings.TrimSpace(title) == "" || len(title) > maxTitleLen {
		panic("title empty or too long")
	}
	if len(description) > maxDescriptionLen {
		panic("description too long")
	}
	if deadlineUnix < 1 || deadlineUnix > 253402214399 {
		panic("invalid deadline")
	}
	deadline := time.Unix(deadlineUnix, 0)
	if !deadline.After(time.Now()) {
		panic("deadline must be in the future")
	}

	id := nextID
	nextID++
	quests.Set(strconv.Itoa(int(id)), &Quest{
		ID:          id,
		Poster:      cur.Previous().Address(),
		Title:       title,
		Description: description,
		RewardUgnot: reward,
		Status:      StatusOpen,
		CreatedAt:   time.Now(),
		Deadline:    deadline,
	})
	return id
}

// ClaimQuest claims an open quest for the caller. The poster cannot claim
// their own quest (that would farm reputation for free).
func ClaimQuest(cur realm, id int64) {
	q := requireAction(id, cur.Previous().Address(), "ClaimQuest")
	q.Status = StatusClaimed
	q.Claimer = cur.Previous().Address()
	save(q)
}

// SubmitProof submits a proof link for a claimed quest. Claimer only.
func SubmitProof(cur realm, id int64, proofURL string) {
	q := requireAction(id, cur.Previous().Address(), "SubmitProof")
	if strings.TrimSpace(proofURL) == "" || len(proofURL) > maxProofLen {
		panic("proof URL empty or too long")
	}
	q.Status = StatusSubmitted
	q.ProofURL = proofURL
	save(q)
}

// ApproveAndPay releases the escrowed reward to the claimer and adds one
// reputation point. Poster only. State flips before coins move, and the
// status check makes a second payout impossible.
func ApproveAndPay(cur realm, id int64) {
	q := requireAction(id, cur.Previous().Address(), "ApproveAndPay")
	q.Status = StatusPaid
	save(q)
	reputation.Set(string(q.Claimer), ReputationOf(q.Claimer)+1)
	paidOut += q.RewardUgnot
	pay(cur, q.Claimer, q.RewardUgnot)
}

// RejectProof sends a submitted quest back to Claimed so the worker can
// submit again. Poster only; the escrow stays locked.
func RejectProof(cur realm, id int64) {
	q := requireAction(id, cur.Previous().Address(), "RejectProof")
	q.Status = StatusClaimed
	q.ProofURL = ""
	q.Rejections++
	save(q)
}

// CancelQuest cancels an unclaimed quest and refunds the full escrow.
// Poster only.
func CancelQuest(cur realm, id int64) {
	q := requireAction(id, cur.Previous().Address(), "CancelQuest")
	q.Status = StatusCancelled
	save(q)
	pay(cur, q.Poster, q.RewardUgnot)
}

// ExpireRefund returns an overdue reward after its applicable window. Anyone may call it; the money only ever goes to the poster.
func ExpireRefund(cur realm, id int64) {
	q := requireAction(id, cur.Previous().Address(), "ExpireRefund")
	q.Status = StatusExpired
	save(q)
	pay(cur, q.Poster, q.RewardUgnot)
}

// ReputationOf returns how many quests an address has completed and been
// paid for.
func ReputationOf(who address) int64 {
	v := reputation.Get(string(who))
	if v == nil {
		return 0
	}
	return v.(int64)
}

// Stats returns board totals for the Render page and for tests.
func Stats() (total int64, paid int64) {
	return nextID, paidOut
}

func mustGetQuest(id int64) *Quest {
	v := quests.Get(strconv.Itoa(int(id)))
	if v == nil {
		panic("unknown quest ID")
	}
	return v.(*Quest)
}

func getQuest(id int64) *Quest {
	v := quests.Get(strconv.Itoa(int(id)))
	if v == nil {
		return nil
	}
	return v.(*Quest)
}

func save(q *Quest) {
	quests.Set(strconv.Itoa(int(q.ID)), q)
}

// mustAttachedUgnot returns the ugnot attached to this call. The direct
// user-call guard must come first: only then does the OriginSend envelope
// equal what this realm actually received.
func mustAttachedUgnot(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls can post quests")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != ugnotDenom || sent[0].Amount <= 0 {
		panic("attach exactly one ugnot coin as the reward")
	}
	return sent[0].Amount
}

// mustNoAttached rejects coins attached to calls that take none, so funds
// can never be stranded in the realm by accident.
func mustNoAttached() {
	if len(unsafe.OriginSend()) != 0 {
		panic("this call takes no coins")
	}
}

// pay moves ugnot out of the realm's own balance. Callers flip quest state
// first; Gno transactions are atomic, so a failed send reverts everything.
func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), ugnotDenom) < amount {
		panic("realm balance below escrow obligation")
	}
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(ugnotDenom, amount)))
}
