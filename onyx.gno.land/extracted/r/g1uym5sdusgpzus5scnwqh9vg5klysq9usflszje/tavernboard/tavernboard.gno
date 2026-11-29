// Package tavernboard is TavernBoard: an on-chain quest bounty board for a
// fantasy tavern, built as a single Gno.land realm.
//
// Patrons register at the tavern door, post quests with a GNOT reward that is
// escrowed in the realm's own bank balance, claim each other's quests, and
// get paid when the poster approves the work. Completing quests earns
// "Renown", the tavern's reputation score, shown on the leaderboard that
// Render serves through gnoweb. There is no backend and no separate
// frontend: all state and all pages live in this realm.
package tavernboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Quest lifecycle statuses.
const (
	StatusOpen      = "open"
	StatusClaimed   = "claimed"
	StatusCompleted = "completed"
	StatusCancelled = "cancelled"
)

// Patron is a registered tavern member and their lifetime statistics.
type Patron struct {
	Nickname     string
	QuestsPosted int64
	QuestsDone   int64
	TotalEarned  int64 // ugnot earned from completed quests
	Renown       int64 // reputation points earned from completed quests
	JoinedAt     time.Time
}

// Quest is one bounty posted on the board. The reward is escrowed in the
// realm's bank balance between PostQuest and ApproveQuest/CancelQuest.
type Quest struct {
	ID          int64
	Poster      address
	Hunter      address // empty while the quest is unclaimed
	Title       string
	Description string
	Reward      int64 // ugnot
	Status      string
	CreatedAt   time.Time
}

var (
	patrons avl.Tree // patron address (string) -> *Patron
	quests  avl.Tree // quest id (decimal string) -> *Quest
	counter int64    // last issued quest id
)

// ---------------------------------------------------------------------------
// Patron registry
// ---------------------------------------------------------------------------

// Register signs the caller up as a tavern patron, or updates the nickname
// of an already registered patron.
func Register(cur realm, nickname string) string {
	caller := cur.Previous().Address()
	if len(nickname) < 3 || len(nickname) > 24 {
		panic("nickname must be 3-24 characters")
	}
	key := caller.String()
	if patrons.Has(key) {
		p := patrons.Get(key).(*Patron)
		p.Nickname = nickname
		patrons.Set(key, p)
		return "nickname updated, " + nickname
	}
	patrons.Set(key, &Patron{
		Nickname: nickname,
		JoinedAt: time.Now(),
	})
	return "welcome to the tavern, " + nickname
}

// GetPatron returns the public profile of one patron.
func GetPatron(addr address) (nickname string, questsPosted int64, questsDone int64, totalEarned int64, renown int64, found bool) {
	p, ok := patronOf(addr)
	if !ok {
		return "", 0, 0, 0, 0, false
	}
	return p.Nickname, p.QuestsPosted, p.QuestsDone, p.TotalEarned, p.Renown, true
}

// ---------------------------------------------------------------------------
// Quest board
// ---------------------------------------------------------------------------

// PostQuest puts a new quest on the board. The caller must attach exactly
// `reward` ugnot to the call; the coins land in the realm's balance and stay
// escrowed until the quest is approved (paid to the hunter) or cancelled
// (refunded to the poster).
func PostQuest(cur realm, title string, description string, reward int64) int64 {
	// unsafe.OriginSend() describes coins that actually landed at this
	// realm only when the caller is a direct EOA call; an intermediate
	// realm could otherwise spend the envelope elsewhere and post quests
	// against the realm's pre-existing balance. See the Gno security
	// guide, "Verifying inbound Coin payments".
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	poster := cur.Previous().Address()
	if _, ok := patronOf(poster); !ok {
		panic("register at the tavern door first")
	}
	if reward <= 0 {
		panic("reward must be positive")
	}
	if len(title) < 3 || len(title) > 80 {
		panic("title must be 3-80 characters")
	}
	if len(description) > 1000 {
		panic("description must be at most 1000 characters")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf("ugnot") != reward {
		panic("attach exactly the quest reward in ugnot")
	}

	counter++
	q := &Quest{
		ID:          counter,
		Poster:      poster,
		Title:       title,
		Description: description,
		Reward:      reward,
		Status:      StatusOpen,
		CreatedAt:   time.Now(),
	}
	quests.Set(questKey(counter), q)

	p, _ := patronOf(poster)
	p.QuestsPosted++
	patrons.Set(poster.String(), p)
	return counter
}

// ClaimQuest assigns an open quest to the caller.
func ClaimQuest(cur realm, id int64) string {
	hunter := cur.Previous().Address()
	if _, ok := patronOf(hunter); !ok {
		panic("register at the tavern door first")
	}
	q := mustQuest(id)
	if q.Status != StatusOpen {
		panic("quest is not open")
	}
	if q.Poster == hunter {
		panic("you cannot claim your own quest")
	}
	q.Hunter = hunter
	q.Status = StatusClaimed
	quests.Set(questKey(id), q)
	return "quest claimed; the tavern is watching, " + hunter.String()
}

// AbandonQuest releases a claimed quest back onto the board. Only the
// hunter who claimed it can abandon it.
func AbandonQuest(cur realm, id int64) string {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	if q.Status != StatusClaimed {
		panic("quest is not claimed")
	}
	if q.Hunter != caller {
		panic("only the hunter can abandon this quest")
	}
	q.Hunter = address("")
	q.Status = StatusOpen
	quests.Set(questKey(id), q)
	return "quest returned to the board"
}

// ApproveQuest marks a claimed quest as done and pays the escrowed reward
// from the realm's balance to the hunter. Only the poster can approve.
// The hunter earns Renown: 10 base points plus 1 per whole GNOT of reward.
func ApproveQuest(cur realm, id int64) string {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	if q.Poster != caller {
		panic("only the poster can approve this quest")
	}
	if q.Status != StatusClaimed {
		panic("quest is not claimed")
	}

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), q.Hunter, chain.NewCoins(chain.NewCoin("ugnot", q.Reward)))

	q.Status = StatusCompleted
	quests.Set(questKey(id), q)

	h, _ := patronOf(q.Hunter)
	h.QuestsDone++
	h.TotalEarned += q.Reward
	h.Renown += 10 + q.Reward/1000000
	patrons.Set(q.Hunter.String(), h)
	return "quest completed; reward paid to the hunter"
}

// RejectQuest sends a claimed quest back to the board without paying out;
// the escrow stays locked. Only the poster can reject.
func RejectQuest(cur realm, id int64) string {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	if q.Poster != caller {
		panic("only the poster can reject this quest")
	}
	if q.Status != StatusClaimed {
		panic("quest is not claimed")
	}
	q.Hunter = address("")
	q.Status = StatusOpen
	quests.Set(questKey(id), q)
	return "quest reopened; the hunt continues"
}

// CancelQuest removes an open quest from the board and refunds the escrowed
// reward to the poster. Only the poster can cancel, and only while the
// quest is still open.
func CancelQuest(cur realm, id int64) string {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	if q.Poster != caller {
		panic("only the poster can cancel this quest")
	}
	if q.Status != StatusOpen {
		panic("only an open quest can be cancelled")
	}

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), q.Poster, chain.NewCoins(chain.NewCoin("ugnot", q.Reward)))

	q.Status = StatusCancelled
	quests.Set(questKey(id), q)
	return "quest cancelled; escrow refunded"
}

// GetQuest returns the public fields of one quest.
func GetQuest(id int64) (poster string, hunter string, title string, reward int64, status string, found bool) {
	q, ok := questOf(id)
	if !ok {
		return "", "", "", 0, "", false
	}
	return q.Poster.String(), q.Hunter.String(), q.Title, q.Reward, q.Status, true
}

// GetStats returns tavern-wide counters.
func GetStats() (patronCount int, questCount int64, openQuests int) {
	open := 0
	quests.Iterate("", "", func(_ string, value any) bool {
		if value.(*Quest).Status == StatusOpen {
			open++
		}
		return false
	})
	return patrons.Size(), counter, open
}

// ---------------------------------------------------------------------------
// Internal helpers
// ---------------------------------------------------------------------------

func questKey(id int64) string {
	return strconv.FormatInt(id, 10)
}

func patronOf(addr address) (*Patron, bool) {
	if !patrons.Has(addr.String()) {
		return nil, false
	}
	return patrons.Get(addr.String()).(*Patron), true
}

func questOf(id int64) (*Quest, bool) {
	key := questKey(id)
	if !quests.Has(key) {
		return nil, false
	}
	return quests.Get(key).(*Quest), true
}

func mustQuest(id int64) *Quest {
	q, ok := questOf(id)
	if !ok {
		panic("quest not found")
	}
	return q
}
