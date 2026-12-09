// Package tavernquests is the Tavern Quests realm: a public quest board
// for the Gnome Tavern. Anyone can post a quest with a GNOT bounty that
// is escrowed by the realm; a gnome claims the quest, the poster marks
// it done and the bounty is paid out, or the poster cancels an unclaimed
// quest and is refunded in full. Every step is on-chain and the board is
// readable in a browser through Render (gnoweb), no wallet needed.
package tavernquests

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

type quest struct {
	id      uint64
	poster  address
	title   string
	bounty  int64 // ugnot held by the realm
	claimer address
	status  string // "open", "claimed", "done", "cancelled"
}

var (
	quests []*quest
	nextID uint64 = 1
)

// PostQuest posts a new quest. The bounty is the ugnot sent with the
// call and is held by the realm until the quest is done or cancelled.
func PostQuest(cur realm, title string) uint64 {
	caller := userCaller(cur)
	title = strings.TrimSpace(title)
	if title == "" {
		panic("quest title is required")
	}
	bounty := unsafe.OriginSend().AmountOf("ugnot")
	if bounty <= 0 {
		panic("a GNOT bounty is required: send ugnot with the call")
	}
	q := &quest{
		id:     nextID,
		poster: caller,
		title:  title,
		bounty: bounty,
		status: "open",
	}
	quests = append(quests, q)
	nextID++
	return q.id
}

// ClaimQuest claims an open quest for the caller. The poster cannot
// claim their own quest.
func ClaimQuest(cur realm, id uint64) {
	caller := userCaller(cur)
	q := find(id)
	if q.status != "open" {
		panic("quest is not open")
	}
	if caller == q.poster {
		panic("the poster cannot claim their own quest")
	}
	q.claimer = caller
	q.status = "claimed"
}

// CompleteQuest is called by the poster of a claimed quest: the escrowed
// bounty is paid to the claimer and the quest is marked done.
func CompleteQuest(cur realm, id uint64) {
	caller := userCaller(cur)
	q := find(id)
	if q.status != "claimed" {
		panic("quest is not claimed")
	}
	if caller != q.poster {
		panic("only the poster can complete the quest")
	}
	pay(cur, q.claimer, q.bounty)
	q.status = "done"
}

// CancelQuest is called by the poster of an open (unclaimed) quest: the
// escrowed bounty is refunded in full and the quest is cancelled.
func CancelQuest(cur realm, id uint64) {
	caller := userCaller(cur)
	q := find(id)
	if q.status != "open" {
		panic("only an open quest can be cancelled")
	}
	if caller != q.poster {
		panic("only the poster can cancel the quest")
	}
	pay(cur, q.poster, q.bounty)
	q.status = "cancelled"
}

// GetQuest returns a one-line snapshot of a single quest.
func GetQuest(id uint64) string {
	q := find(id)
	return "#" + strconv.FormatUint(q.id, 10) + " [" + q.status + "] " + q.title +
		" — bounty " + strconv.FormatInt(q.bounty, 10) + "ugnot, poster " +
		q.poster.String() + ", claimer " + addrOrDash(q.claimer)
}

// OpenCount returns how many quests are currently open.
func OpenCount() int {
	n := 0
	for _, q := range quests {
		if q.status == "open" {
			n++
		}
	}
	return n
}

// EscrowTotal returns the ugnot currently held across open and claimed
// quests.
func EscrowTotal() int64 {
	var total int64
	for _, q := range quests {
		if q.status == "open" || q.status == "claimed" {
			total += q.bounty
		}
	}
	return total
}

// Render draws the quest board as markdown for gnoweb.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# 🗺️ Tavern Quests\n\n")
	b.WriteString("Post a quest, stake a GNOT bounty, and let a travelling gnome earn it.\n\n")
	b.WriteString("Quests open: **" + strconv.Itoa(OpenCount()) + "** · GNOT escrowed: **" +
		strconv.FormatInt(EscrowTotal(), 10) + "ugnot**\n\n")
	if len(quests) == 0 {
		b.WriteString("_The board is empty. Post the first quest!_\n")
		return b.String()
	}
	b.WriteString("| # | Status | Quest | Bounty (ugnot) | Poster | Claimer |\n")
	b.WriteString("|---|--------|-------|----------------|--------|---------|\n")
	for _, q := range quests {
		b.WriteString("| " + strconv.FormatUint(q.id, 10) + " | " + q.status + " | " + q.title +
			" | " + strconv.FormatInt(q.bounty, 10) + " | " + short(q.poster) + " | " +
			claimerShort(q.claimer) + " |\n")
	}
	return b.String()
}

// userCaller returns the EOA behind a direct user call, rejecting
// realm-to-realm calls so the origin-send envelope cannot be consumed
// by an intermediate realm.
func userCaller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls are accepted")
	}
	return cur.Previous().Address()
}

func find(id uint64) *quest {
	for _, q := range quests {
		if q.id == id {
			return q
		}
	}
	panic("quest not found")
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

func addrOrDash(a address) string {
	if a == address("") {
		return "-"
	}
	return a.String()
}

func short(a address) string {
	s := a.String()
	if len(s) > 10 {
		return s[:6] + "…" + s[len(s)-4:]
	}
	return s
}

func claimerShort(a address) string {
	if a == address("") {
		return "—"
	}
	return short(a)
}
