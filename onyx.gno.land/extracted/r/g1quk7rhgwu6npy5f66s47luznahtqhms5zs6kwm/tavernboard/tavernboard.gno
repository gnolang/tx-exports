// Package tavernboard implements the Tavern Board: an escrowed quest
// board on Gno.land.
//
// Anyone can post a quest with a ugnot reward that is locked in escrow
// at creation time. A hunter claims the quest, submits proof of work,
// and the poster releases the escrowed reward to the hunter. The poster
// can cancel an unclaimed quest (refund) or open a dispute on a claimed
// quest; disputes are resolved by the poster in this phase-1 version
// (see README.md — a neutral arbiter role is planned for phase 2).
//
// Payment safety: CreateQuest only accepts a direct user call
// (maketx call) and checks unsafe.OriginSend() against the reward, so
// the escrowed amount is guaranteed to have landed at this realm —
// intermediate code realms or `maketx run` scripts cannot fake the
// payment. All coin movements follow checks-effects-interactions: realm
// state is updated before the banker sends any coins.
package tavernboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Quest statuses.
const (
	StatusOpen      = 0
	StatusClaimed   = 1
	StatusDone      = 2
	StatusCancelled = 3
	StatusDisputed  = 4
)

// Input limits (bytes) to bound on-chain storage per quest.
const (
	maxTitleLen       = 120
	maxDescriptionLen = 1000
	maxProofLen       = 1000
	// maxReward is 1,000,000,000,000 ugnot = 1,000 GNOT.
	maxReward = int64(1000000000000)
)

// Quest is a single escrowed task on the board.
type Quest struct {
	poster      address
	hunter      address
	reward      int64 // ugnot, locked in escrow at creation
	status      int
	title       string
	description string
	proof       string
}

var (
	quests       avl.Tree // quest id (string) -> *Quest
	questCounter int
)

// CreateQuest posts a new quest and locks its reward in escrow.
// Call with `-send <reward>ugnot` (exactly one coin type, ugnot only).
// Returns the new quest id.
//
// Only a direct user call is accepted: unsafe.OriginSend() describes a
// real receipt at this realm only when the caller is a pure EOA. Keep
// the IsUserCall guard and the amount check together — removing either
// reopens the phantom-payment bypass (see effective-gno.md,
// "Verifying inbound Coin payments").
func CreateQuest(cur realm, title, description string) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	if len(title) == 0 || len(title) > maxTitleLen {
		panic("title must be 1-120 characters")
	}
	if len(description) == 0 || len(description) > maxDescriptionLen {
		panic("description must be 1-1000 characters")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" {
		panic("quest reward must be sent as ugnot only")
	}
	reward := sent[0].Amount
	if reward <= 0 || reward > maxReward {
		panic("reward must be between 1 and 1000000000000 ugnot")
	}
	poster := cur.Previous().Address()
	questCounter++
	id := questCounter
	quests.Set(strconv.Itoa(id), &Quest{
		poster:      poster,
		reward:      reward,
		status:      StatusOpen,
		title:       title,
		description: description,
	})
	return id
}

// ClaimQuest lets anyone except the poster claim an open quest.
func ClaimQuest(cur realm, id int) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	if q.status != StatusOpen {
		panic("quest is not open")
	}
	if caller == q.poster {
		panic("poster cannot claim own quest")
	}
	q.hunter = caller
	q.status = StatusClaimed
}

// SubmitProof lets the hunter attach proof of completed work.
// The poster releases the reward only after proof is submitted.
func SubmitProof(cur realm, id int, proof string) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	if q.status != StatusClaimed {
		panic("quest is not claimed")
	}
	if caller != q.hunter {
		panic("only the hunter can submit proof")
	}
	if len(proof) == 0 || len(proof) > maxProofLen {
		panic("proof must be 1-1000 characters")
	}
	q.proof = proof
}

// ReleaseReward pays the escrowed reward to the hunter.
// Only the poster, only after the hunter submitted proof.
// State is updated before coins move (checks-effects-interactions).
func ReleaseReward(cur realm, id int) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	if q.status != StatusClaimed {
		panic("quest is not claimed")
	}
	if caller != q.poster {
		panic("only the poster can release the reward")
	}
	if q.proof == "" {
		panic("hunter has not submitted proof yet")
	}
	hunter := q.hunter
	reward := q.reward
	q.status = StatusDone
	payOut(cur, hunter, reward)
}

// CancelQuest refunds the escrowed reward to the poster.
// Only the poster, only while the quest is still open (unclaimed).
// State is updated before coins move (checks-effects-interactions).
func CancelQuest(cur realm, id int) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	if q.status != StatusOpen {
		panic("only an open quest can be cancelled")
	}
	if caller != q.poster {
		panic("only the poster can cancel the quest")
	}
	poster := q.poster
	reward := q.reward
	q.status = StatusCancelled
	payOut(cur, poster, reward)
}

// DisputeQuest opens a dispute on a claimed quest.
// Either the poster or the hunter can dispute; the reward stays locked
// in escrow until the poster resolves it.
func DisputeQuest(cur realm, id int) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	if q.status != StatusClaimed {
		panic("only a claimed quest can be disputed")
	}
	if caller != q.poster && caller != q.hunter {
		panic("only the poster or the hunter can dispute")
	}
	q.status = StatusDisputed
}

// ResolveDispute settles a disputed quest. Only the poster.
// payHunter=true pays the escrowed reward to the hunter (work accepted);
// payHunter=false refunds it to the poster (work rejected).
// State is updated before coins move (checks-effects-interactions).
func ResolveDispute(cur realm, id int, payHunter bool) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	if q.status != StatusDisputed {
		panic("quest is not disputed")
	}
	if caller != q.poster {
		panic("only the poster can resolve the dispute")
	}
	var to address
	if payHunter {
		to = q.hunter
		q.status = StatusDone
	} else {
		to = q.poster
		q.status = StatusCancelled
	}
	payOut(cur, to, q.reward)
}

// GetQuest returns the quest with the given id, or panics if unknown.
func GetQuest(id int) *Quest {
	return mustGet(id)
}

// QuestCount returns the number of quests ever created.
func QuestCount() int {
	return questCounter
}

// GetQuestInfo returns a quest's fields as plain values, convenient for
// CLI/gnoweb reads without dereferencing a *Quest.
func GetQuestInfo(id int) (poster, hunter address, reward int64, status int, title, description, proof string) {
	q := mustGet(id)
	return q.poster, q.hunter, q.reward, q.status, q.title, q.description, q.proof
}

// Render lists quests on the board home page, or one quest's detail.
// User-supplied text is sanitized before it reaches the markdown output.
func Render(path string) string {
	if path == "" { // board home: newest first, max 20
		output := "# Tavern Board\n\n"
		output += "Quests with escrowed ugnot rewards. Post a quest, claim it, prove the work, get paid.\n\n"
		size := quests.Size()
		shown := 0
		quests.ReverseIterateByOffset(size-20, 20, func(key string, value any) bool {
			q := value.(*Quest)
			output += ufmt.Sprintf("- #%s [%s] %s — %dugnot\n",
				key, statusName(q.status), sanitize.InlineText(q.title), q.reward)
			shown++
			return false
		})
		if shown == 0 {
			output += "No quests yet. Be the first to post one.\n"
		}
		return output
	}
	q := quests.Get(path)
	if q == nil {
		return "404 — quest not found"
	}
	quest := q.(*Quest)
	output := ufmt.Sprintf("# Quest #%s\n\n", path)
	output += ufmt.Sprintf("- Status: %s\n", statusName(quest.status))
	output += ufmt.Sprintf("- Poster: %s\n", quest.poster)
	if quest.hunter != "" {
		output += ufmt.Sprintf("- Hunter: %s\n", quest.hunter)
	}
	output += ufmt.Sprintf("- Reward: %dugnot (escrowed)\n\n", quest.reward)
	output += ufmt.Sprintf("## %s\n\n", sanitize.InlineText(quest.title))
	output += sanitize.InlineText(quest.description) + "\n"
	if quest.proof != "" {
		output += "\n## Proof\n\n" + sanitize.InlineText(quest.proof) + "\n"
	}
	return output
}

// payOut sends amount ugnot from this realm to `to`.
// Caller must have updated realm state before calling (CEI).
func payOut(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

// mustGet loads a quest by id or panics.
func mustGet(id int) *Quest {
	q := quests.Get(strconv.Itoa(id))
	if q == nil {
		panic("unknown quest id")
	}
	return q.(*Quest)
}

func statusName(status int) string {
	switch status {
	case StatusOpen:
		return "Open"
	case StatusClaimed:
		return "Claimed"
	case StatusDone:
		return "Done"
	case StatusCancelled:
		return "Cancelled"
	case StatusDisputed:
		return "Disputed"
	default:
		return "Unknown"
	}
}
