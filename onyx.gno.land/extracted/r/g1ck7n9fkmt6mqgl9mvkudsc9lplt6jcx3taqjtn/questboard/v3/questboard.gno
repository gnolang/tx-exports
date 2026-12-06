// Package questboard is a bounty board that tells people when it is their turn.
//
// A poster escrows GNOT with a quest. A hunter claims it, and the poster gets
// a Crier notice whose Open button lands on the prefilled Approve form.
// Approving pays the escrow to the hunter, who gets a payment notice.
// Every state change also emits its own event naming the addresses involved.
package questboard

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/r/sys/users"

	"gno.land/p/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/crier/notice"
	crier "gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/crier/v3"
)

const (
	MaxTitleLen = 60
	MinReward   = 1000 // ugnot
	denom       = "ugnot"
)

type Status string

const (
	Open      Status = "open"
	Claimed   Status = "claimed"
	Paid      Status = "paid"
	Cancelled Status = "cancelled"
)

type Quest struct {
	ID     uint64
	Poster address
	Hunter address // set while claimed and once paid
	Title  string
	Reward int64 // ugnot held in escrow until paid or cancelled
	Status Status
	Height int64
}

var (
	quests  []*Quest // quests[i].ID == i+1
	escrow  int64    // sum of Reward over open and claimed quests
	paidOut int64
)

// Post creates a quest. The GNOT sent with the call is the reward, held by
// this realm until the poster approves a hunter or cancels.
func Post(cur realm, title string) uint64 {
	poster := userOf(cur)
	title = strings.TrimSpace(title)
	if len(title) > MaxTitleLen {
		panic("title too long (max 60 bytes)")
	}
	if msg := notice.Check(notice.Info, title, "", ""); msg != "" {
		panic(msg)
	}
	sent := unsafe.OriginSend()
	reward := sent.AmountOf(denom)
	if len(sent) != 1 || reward < MinReward {
		panic("send the reward in ugnot with the call (at least 1000ugnot)")
	}

	q := &Quest{
		ID:     uint64(len(quests) + 1),
		Poster: poster,
		Title:  title,
		Reward: reward,
		Status: Open,
		Height: runtime.ChainHeight(),
	}
	quests = append(quests, q)
	escrow += reward
	chain.Emit("QuestPosted", "id", idStr(q.ID), "poster", poster.String(), "reward", strconv.FormatInt(reward, 10))
	return q.ID
}

// Claim marks an open quest as done by you. The poster is notified.
func Claim(cur realm, id uint64) {
	hunter := userOf(cur)
	q := mustGet(id)
	if q.Status != Open {
		panic("quest is not open")
	}
	if hunter == q.Poster {
		panic("you cannot claim your own quest")
	}
	q.Status = Claimed
	q.Hunter = hunter
	chain.Emit("QuestClaimed", "id", idStr(id), "poster", q.Poster.String(), "hunter", hunter.String())

	crier.Notify(cross(cur), q.Poster, string(notice.Action),
		clip(nameOf(hunter)+" claimed \""+q.Title+"\". Approve to pay "+gnot(q.Reward)),
		"Quest #"+idStr(id)+". Reject to reopen it.",
		notice.ActionLink(selfPath(), "Approve", "id", idStr(id), "hunter", hunter.String()))
}

// Approve pays the escrowed reward to `hunter`, who must be the one holding
// the claim now. Naming the hunter keeps an old Claim notice, still sitting
// in the poster's inbox after a Reject, from paying whoever claimed next.
func Approve(cur realm, id uint64, hunter address) {
	q := claimedBy(cur, id, hunter)
	q.Status = Paid
	escrow -= q.Reward
	paidOut += q.Reward
	send(cur, q.Hunter, q.Reward)
	chain.Emit("QuestPaid", "id", idStr(id), "poster", q.Poster.String(), "hunter", q.Hunter.String(),
		"reward", strconv.FormatInt(q.Reward, 10))

	crier.Notify(cross(cur), q.Hunter, string(notice.Payment),
		clip("You were paid "+gnot(q.Reward)+" for \""+q.Title+"\""),
		"Approved by "+nameOf(q.Poster)+".",
		questLink(id))
}

// Reject turns down `hunter`'s claim. The quest is open again and the
// hunter is told.
func Reject(cur realm, id uint64, hunter address) {
	q := claimedBy(cur, id, hunter)
	q.Status = Open
	q.Hunter = ""
	chain.Emit("QuestRejected", "id", idStr(id), "poster", q.Poster.String(), "hunter", hunter.String())

	crier.Notify(cross(cur), hunter, string(notice.Info),
		clip(nameOf(q.Poster)+" rejected your claim on \""+q.Title+"\""),
		"The quest is open again.",
		questLink(id))
}

// Cancel refunds an unclaimed quest's reward to its poster.
func Cancel(cur realm, id uint64) {
	q := posterQuest(cur, id)
	if q.Status != Open {
		panic("only an open quest can be cancelled")
	}
	q.Status = Cancelled
	escrow -= q.Reward
	send(cur, q.Poster, q.Reward)
	chain.Emit("QuestCancelled", "id", idStr(id), "poster", q.Poster.String(), "reward", strconv.FormatInt(q.Reward, 10))
}

// Get returns quest `id`, or nil.
func Get(id uint64) *Quest {
	if id == 0 || id > uint64(len(quests)) {
		return nil
	}
	q := *quests[id-1]
	return &q
}

// Escrow returns the ugnot this realm holds for open and claimed quests.
func Escrow() int64 { return escrow }

// --- helpers ---

// userOf returns the wallet calling directly. Post reads OriginSend, which
// only describes a payment to this realm when no realm sits in between, so
// every write takes a direct wallet call for the same rule everywhere.
func userOf(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call this directly from your wallet")
	}
	return prev.Address()
}

func posterQuest(cur realm, id uint64) *Quest {
	caller := userOf(cur)
	q := mustGet(id)
	if caller != q.Poster {
		panic("only the poster can do this")
	}
	return q
}

func claimedBy(cur realm, id uint64, hunter address) *Quest {
	q := posterQuest(cur, id)
	if q.Status != Claimed {
		panic("quest is not claimed")
	}
	if q.Hunter != hunter {
		panic("quest is claimed by " + q.Hunter.String() + ", not " + hunter.String())
	}
	return q
}

func mustGet(id uint64) *Quest {
	if id == 0 || id > uint64(len(quests)) {
		panic("no such quest")
	}
	return quests[id-1]
}

func send(cur realm, to address, amount int64) {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.Coins{{denom, amount}})
}

func selfPath() string { return unsafe.CurrentRealm().PkgPath() }

func questLink(id uint64) string {
	return notice.LinkFromPkgPath(selfPath()) + ":q/" + idStr(id)
}

func idStr(id uint64) string { return strconv.FormatUint(id, 10) }

// nameOf shows "@name" for registered users, else a short address.
func nameOf(a address) string {
	if u := users.ResolveAddress(a); u != nil {
		return "@" + u.Name()
	}
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-5:]
}

// gnot formats ugnot as GNOT: 2000000 -> "2 GNOT", 1500000 -> "1.5 GNOT".
func gnot(ugnot int64) string {
	whole := strconv.FormatInt(ugnot/1000000, 10)
	frac := ugnot % 1000000
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strconv.FormatInt(frac+1000000, 10)[1:]
	return whole + "." + strings.TrimRight(f, "0") + " GNOT"
}

// clip keeps a notice title under Crier's 140-byte limit without splitting
// a UTF-8 character.
func clip(s string) string {
	if len(s) <= notice.MaxTitleLen {
		return s
	}
	cut := notice.MaxTitleLen - 3
	for cut > 0 && s[cut]&0xC0 == 0x80 {
		cut--
	}
	return s[:cut] + "..."
}
