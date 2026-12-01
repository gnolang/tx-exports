package tavernboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	denomUGNOT  = "ugnot"
	maxTitleLen = 120
	maxDescLen  = 2000
)

var (
	quests    avl.Tree // quest key ("00000001") -> *Quest
	nextID    int
	admin     address
	boardName string
	boardDesc string
)

// emptyAddr is the zero address: no claimer yet.
var emptyAddr address

func init(cur realm) {
	// During initialization the previous realm is the publisher of the
	// realm (the EOA that deployed it), so capturing it here records the
	// board keeper without hardcoding an address.
	admin = cur.Previous().Address()
	boardName = "Tavern Board"
	boardDesc = "Quests and bounties posted by travellers, paid in GNOT held in escrow by this realm. Post a quest, claim one, do the work, get paid — no middleman, no server."
}

// questKey returns the zero-padded AVL key for a quest id, so iteration
// visits quests in numeric id order.
func questKey(id int) string {
	return ufmt.Sprintf("%08d", id)
}

// getQuest returns the stored quest or panics if the id does not exist.
func getQuest(id int) *Quest {
	v := quests.Get(questKey(id))
	if v == nil {
		panic("quest not found")
	}
	return v.(*Quest)
}

// payFromEscrow sends `amount` ugnot from the realm's escrow to `to`.
// The realm can only ever send its own coins, so this is the single
// choke point for money leaving the board.
func payFromEscrow(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.Coin{Denom: denomUGNOT, Amount: amount}))
}

// PostQuest creates a quest and escrows its reward.
//
// The caller must attach exactly `reward` ugnot with -send. Only a direct
// user call is accepted: unsafe.OriginSend() describes a real receipt at
// this realm only when the caller is a pure EOA. An intermediate code
// realm or a `maketx run` ephemeral realm could attach -send to the tx
// but spend the envelope elsewhere, leaving OriginSend() describing a
// phantom payment (see effective-gno.md, "Verifying inbound Coin payments").
func PostQuest(cur realm, title, description string, reward int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls can post quests")
	}
	if title == "" || len(title) > maxTitleLen {
		panic("title must be 1-120 characters")
	}
	if len(description) > maxDescLen {
		panic("description must be at most 2000 characters")
	}
	if reward <= 0 {
		panic("reward must be positive")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denomUGNOT || sent[0].Amount != reward {
		panic("must send exactly the reward amount in ugnot")
	}
	poster := cur.Previous().Address()
	nextID++
	q := &Quest{
		id:          nextID,
		title:       title,
		description: description,
		poster:      poster,
		reward:      reward,
		status:      StatusOpen,
		createdAt:   time.Now(),
	}
	quests.Set(questKey(q.id), q)
	chain.Emit("QuestPosted", "id", strconv.Itoa(q.id), "poster", poster.String(), "reward", strconv.Itoa(int(reward))+"ugnot")
	return q.id
}

// ClaimQuest takes an open quest. The poster cannot claim their own quest.
func ClaimQuest(cur realm, id int) {
	caller := cur.Previous().Address()
	q := getQuest(id)
	if q.status != StatusOpen {
		panic("quest is not open")
	}
	if caller == q.poster {
		panic("poster cannot claim their own quest")
	}
	q.status = StatusClaimed
	q.claimer = caller
	q.claimedAt = time.Now()
	chain.Emit("QuestClaimed", "id", strconv.Itoa(id), "claimer", caller.String())
}

// ReleaseQuest gives a claimed quest back to the board. Only the claimer
// can release it; the escrowed reward stays locked in the realm.
func ReleaseQuest(cur realm, id int) {
	caller := cur.Previous().Address()
	q := getQuest(id)
	if q.status != StatusClaimed {
		panic("quest is not claimed")
	}
	if caller != q.claimer {
		panic("only the claimer can release a quest")
	}
	q.status = StatusOpen
	q.claimer = emptyAddr
	q.claimedAt = time.Time{}
	chain.Emit("QuestReleased", "id", strconv.Itoa(id))
}

// CompleteQuest marks a claimed quest done and pays the escrowed reward
// to the claimer. Only the poster can complete it.
func CompleteQuest(cur realm, id int) {
	caller := cur.Previous().Address()
	q := getQuest(id)
	if q.status != StatusClaimed {
		panic("quest is not claimed")
	}
	if caller != q.poster {
		panic("only the poster can complete a quest")
	}
	payFromEscrow(cur, q.claimer, q.reward)
	q.status = StatusDone
	q.completedAt = time.Now()
	chain.Emit("QuestCompleted", "id", strconv.Itoa(id), "claimer", q.claimer.String(), "reward", strconv.Itoa(int(q.reward))+"ugnot")
}

// CancelQuest cancels an open quest and refunds the escrowed reward to
// the poster. Only the poster can cancel, and only while the quest is
// still open (a claimed quest must be completed, not cancelled).
func CancelQuest(cur realm, id int) {
	caller := cur.Previous().Address()
	q := getQuest(id)
	if q.status != StatusOpen {
		panic("only an open quest can be cancelled")
	}
	if caller != q.poster {
		panic("only the poster can cancel a quest")
	}
	payFromEscrow(cur, q.poster, q.reward)
	q.status = StatusCancelled
	chain.Emit("QuestCancelled", "id", strconv.Itoa(id), "poster", q.poster.String())
}

// GetQuest returns a copy of one quest by id.
func GetQuest(id int) Quest {
	return *getQuest(id)
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() int {
	return nextID
}

// ListQuests returns copies of all quests, in id order.
func ListQuests() []Quest {
	out := []Quest{}
	quests.Iterate("", "", func(key string, value any) bool {
		out = append(out, *value.(*Quest))
		return false
	})
	return out
}

// BoardName returns the display name of the board.
func BoardName() string {
	return boardName
}

// BoardDescription returns the display description of the board.
func BoardDescription() string {
	return boardDesc
}

// SetBoardInfo updates the board name and description. Only the board
// keeper (the deployer) can do this. It never touches escrowed funds.
func SetBoardInfo(cur realm, name, description string) {
	if cur.Previous().Address() != admin {
		panic("only the board keeper can change board info")
	}
	if name == "" || len(name) > maxTitleLen {
		panic("name must be 1-120 characters")
	}
	if len(description) > maxDescLen {
		panic("description must be at most 2000 characters")
	}
	boardName = name
	boardDesc = description
}
