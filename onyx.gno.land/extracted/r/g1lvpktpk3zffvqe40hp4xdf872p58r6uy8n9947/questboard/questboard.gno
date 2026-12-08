// Package questboard implements Tavern Quest Board: an on-chain quest
// board for Gno.land where adventurers post quests backed by escrowed
// points, other adventurers claim them, submit proof of work, and get
// paid on approval. Points are an internal ledger (no coins are held),
// so the whole loop is playable with zero funds: join, post, claim,
// prove, approve, climb the leaderboard.
package questboard

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
)

// Quest statuses.
const (
	StatusOpen      = "open"
	StatusClaimed   = "claimed"
	StatusSubmitted = "submitted"
	StatusDone      = "done"
	StatusCancelled = "cancelled"
	StatusExpired   = "expired"
)

// Economy and input limits.
const (
	JoinGrantPoints   = 100
	MinReward         = 1
	MaxReward         = 10000
	MinDurationBlocks = 100
	MaxDurationBlocks = 1000000
	MaxNameLen        = 32
	MaxTitleLen       = 80
	MaxDescLen        = 500
	MaxProofLen       = 500
	MaxRejections     = 3
	ReputationPerDone = 10
)

// Events emitted for indexers and the demo.
const (
	EventJoined       = "AdventurerJoined"
	EventQuestPosted  = "QuestPosted"
	EventQuestClaimed = "QuestClaimed"
	EventProofSent    = "ProofSubmitted"
	EventQuestDone    = "QuestApproved"
	EventQuestReject  = "QuestRejected"
	EventQuestCancel  = "QuestCancelled"
	EventQuestExpired = "QuestExpired"
)

type Adventurer struct {
	Addr       address
	Name       string
	Points     int
	Completed  int
	Posted     int
	Reputation int
}

type Quest struct {
	ID             int
	Poster         address
	Title          string
	Desc           string
	Reward         int
	Status         string
	Hunter         address
	Proof          string
	CreatedHeight  int64
	DeadlineHeight int64
	Rejections     int
}

var (
	adventurers []Adventurer
	quests      []Quest
	nextQuestID = 1
)

// --- internal helpers -------------------------------------------------------

func caller(cur realm) address {
	return cur.Previous().Address()
}

func findAdventurer(addr address) int {
	for i := range adventurers {
		if adventurers[i].Addr == addr {
			return i
		}
	}
	return -1
}

func mustAdventurer(addr address) int {
	i := findAdventurer(addr)
	if i < 0 {
		panic("questboard: join the tavern first with Join(name)")
	}
	return i
}

func findQuest(id int) int {
	for i := range quests {
		if quests[i].ID == id {
			return i
		}
	}
	return -1
}

func mustQuest(id int) int {
	i := findQuest(id)
	if i < 0 {
		panic("questboard: quest not found")
	}
	return i
}

func checkLen(field, value string, max int) {
	if len(value) == 0 {
		panic("questboard: " + field + " must not be empty")
	}
	if len(value) > max {
		panic("questboard: " + field + " is too long (max " + strconv.Itoa(max) + " chars)")
	}
}

func isExpired(q Quest) bool {
	return runtime.ChainHeight() > q.DeadlineHeight
}

// --- crossing functions -----------------------------------------------------

// Join registers the caller as an adventurer with a unique tavern name
// and grants the starting point balance.
func Join(cur realm, name string) string {
	addr := caller(cur)
	checkLen("name", name, MaxNameLen)
	if findAdventurer(addr) >= 0 {
		panic("questboard: already joined")
	}
	lower := strings.ToLower(name)
	for i := range adventurers {
		if strings.ToLower(adventurers[i].Name) == lower {
			panic("questboard: name already taken")
		}
	}
	adventurers = append(adventurers, Adventurer{
		Addr:   addr,
		Name:   name,
		Points: JoinGrantPoints,
	})
	chain.Emit(EventJoined, "addr", addr.String(), "name", name)
	return name
}

// PostQuest escrows reward points from the poster and opens a quest for
// durationBlocks blocks. Returns the new quest ID.
func PostQuest(cur realm, title, desc string, reward int, durationBlocks int64) int {
	addr := caller(cur)
	pi := mustAdventurer(addr)
	checkLen("title", title, MaxTitleLen)
	checkLen("desc", desc, MaxDescLen)
	if reward < MinReward || reward > MaxReward {
		panic("questboard: reward out of range")
	}
	if durationBlocks < MinDurationBlocks || durationBlocks > MaxDurationBlocks {
		panic("questboard: duration out of range")
	}
	if adventurers[pi].Points < reward {
		panic("questboard: not enough points for this reward")
	}
	adventurers[pi].Points -= reward
	adventurers[pi].Posted++

	now := runtime.ChainHeight()
	id := nextQuestID
	nextQuestID++
	quests = append(quests, Quest{
		ID:             id,
		Poster:         addr,
		Title:          title,
		Desc:           desc,
		Reward:         reward,
		Status:         StatusOpen,
		CreatedHeight:  now,
		DeadlineHeight: now + durationBlocks,
	})
	chain.Emit(EventQuestPosted,
		"id", strconv.Itoa(id),
		"poster", addr.String(),
		"reward", strconv.Itoa(reward))
	return id
}

// ClaimQuest assigns an open quest to the caller.
func ClaimQuest(cur realm, id int) bool {
	addr := caller(cur)
	mustAdventurer(addr)
	qi := mustQuest(id)
	q := &quests[qi]
	if q.Status != StatusOpen {
		panic("questboard: quest is not open")
	}
	if q.Poster == addr {
		panic("questboard: you cannot claim your own quest")
	}
	if isExpired(*q) {
		panic("questboard: quest has expired")
	}
	q.Hunter = addr
	q.Status = StatusClaimed
	chain.Emit(EventQuestClaimed, "id", strconv.Itoa(id), "hunter", addr.String())
	return true
}

// SubmitProof records the hunter's proof of work (a link or short text).
func SubmitProof(cur realm, id int, proof string) bool {
	addr := caller(cur)
	qi := mustQuest(id)
	q := &quests[qi]
	if q.Status != StatusClaimed {
		panic("questboard: quest is not in claimed state")
	}
	if q.Hunter != addr {
		panic("questboard: only the hunter can submit proof")
	}
	checkLen("proof", proof, MaxProofLen)
	if isExpired(*q) {
		panic("questboard: quest has expired")
	}
	q.Proof = proof
	q.Status = StatusSubmitted
	chain.Emit(EventProofSent, "id", strconv.Itoa(id), "hunter", addr.String())
	return true
}

// ApproveQuest pays the escrowed reward to the hunter and awards reputation.
func ApproveQuest(cur realm, id int) bool {
	addr := caller(cur)
	qi := mustQuest(id)
	q := &quests[qi]
	if q.Status != StatusSubmitted {
		panic("questboard: no proof awaiting approval")
	}
	if q.Poster != addr {
		panic("questboard: only the poster can approve")
	}
	hi := mustAdventurer(q.Hunter)
	adventurers[hi].Points += q.Reward
	adventurers[hi].Completed++
	adventurers[hi].Reputation += ReputationPerDone
	q.Status = StatusDone
	chain.Emit(EventQuestDone,
		"id", strconv.Itoa(id),
		"hunter", q.Hunter.String(),
		"reward", strconv.Itoa(q.Reward))
	return true
}

// RejectQuest sends the quest back to the hunter for another attempt.
// After MaxRejections rejections the quest reopens for a new hunter.
func RejectQuest(cur realm, id int) bool {
	addr := caller(cur)
	qi := mustQuest(id)
	q := &quests[qi]
	if q.Status != StatusSubmitted {
		panic("questboard: no proof awaiting review")
	}
	if q.Poster != addr {
		panic("questboard: only the poster can reject")
	}
	q.Rejections++
	q.Proof = ""
	if q.Rejections >= MaxRejections {
		q.Hunter = address("")
		q.Status = StatusOpen
	} else {
		q.Status = StatusClaimed
	}
	chain.Emit(EventQuestReject,
		"id", strconv.Itoa(id),
		"rejections", strconv.Itoa(q.Rejections))
	return true
}

// CancelQuest refunds an unclaimed quest to its poster.
func CancelQuest(cur realm, id int) bool {
	addr := caller(cur)
	qi := mustQuest(id)
	q := &quests[qi]
	if q.Status != StatusOpen {
		panic("questboard: only open quests can be cancelled")
	}
	if q.Poster != addr {
		panic("questboard: only the poster can cancel")
	}
	pi := mustAdventurer(addr)
	adventurers[pi].Points += q.Reward
	q.Status = StatusCancelled
	chain.Emit(EventQuestCancel, "id", strconv.Itoa(id))
	return true
}

// ExpireQuest refunds a quest whose deadline has passed. Anyone may call it.
func ExpireQuest(cur realm, id int) bool {
	qi := mustQuest(id)
	q := &quests[qi]
	if q.Status == StatusDone || q.Status == StatusCancelled || q.Status == StatusExpired {
		panic("questboard: quest is already closed")
	}
	if !isExpired(*q) {
		panic("questboard: quest has not expired yet")
	}
	pi := mustAdventurer(q.Poster)
	adventurers[pi].Points += q.Reward
	q.Status = StatusExpired
	chain.Emit(EventQuestExpired, "id", strconv.Itoa(id))
	return true
}

// --- read-only getters ------------------------------------------------------

// GetAdventurer returns the profile of addr. joined is false for strangers.
func GetAdventurer(addr address) (name string, points, completed, reputation int, joined bool) {
	i := findAdventurer(addr)
	if i < 0 {
		return "", 0, 0, 0, false
	}
	a := adventurers[i]
	return a.Name, a.Points, a.Completed, a.Reputation, true
}

// GetQuest returns the public fields of a quest.
func GetQuest(id int) (title, desc, status string, reward int, poster, hunter address, deadline int64, found bool) {
	i := findQuest(id)
	if i < 0 {
		return "", "", "", 0, address(""), address(""), 0, false
	}
	q := quests[i]
	return q.Title, q.Desc, q.Status, q.Reward, q.Poster, q.Hunter, q.DeadlineHeight, true
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() int {
	return len(quests)
}

// AdventurerCount returns how many adventurers have joined.
func AdventurerCount() int {
	return len(adventurers)
}

// OpenQuestCount returns how many quests are currently claimable.
func OpenQuestCount() int {
	n := 0
	for i := range quests {
		if quests[i].Status == StatusOpen && !isExpired(quests[i]) {
			n++
		}
	}
	return n
}
