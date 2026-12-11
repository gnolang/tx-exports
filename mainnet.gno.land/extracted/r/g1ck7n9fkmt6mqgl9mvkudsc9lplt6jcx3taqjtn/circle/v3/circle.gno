// Package circle is a rotating savings circle (an "arisan").
//
// A fixed group puts in the same amount every round, and each round the whole
// pot goes to the next member in line. With 3 members at 1 GNOT, every member
// pays 3 GNOT over 3 rounds and receives one 3 GNOT pot.
//
// The hard part of a circle is people forgetting their turn, so it leans on
// Crier: when a round opens, every member gets an "action" notice whose
// button opens the Contribute form with the amount filled in. When the pot
// pays out, the recipient gets a "payment" notice, and the next round's
// reminder tells everyone who was paid.
package circle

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
	MaxNameLen      = 40
	MinMembers      = 2
	MaxMembers      = 12
	MinContribution = 1000          // ugnot
	MaxContribution = 1000000000000 // 1M GNOT; keeps pot math far from overflow
	denom           = "ugnot"
)

type Circle struct {
	ID           uint64
	Name         string
	Creator      address
	Contribution int64     // ugnot each member puts in per round
	Members      []address // payout order: round N pays Members[N-1]
	Round        int       // 1-based; > len(Members) once finished
	Paid         []bool    // Paid[i]: Members[i] contributed this round
	PaidOut      int64     // ugnot paid out in finished rounds
	Height       int64
}

var (
	circles []*Circle // circles[i].ID == i+1
	held    int64     // ugnot contributed to rounds that have not paid out yet
)

// Create starts a circle. `members` is a comma-separated list of g1
// addresses in payout order and must include you. Round 1 opens at once.
func Create(cur realm, name string, contribution int64, members string) uint64 {
	creator := userOf(cur)
	name = strings.TrimSpace(name)
	if len(name) > MaxNameLen {
		panic("name too long (max 40 bytes)")
	}
	if msg := notice.Check(notice.Info, name, "", ""); msg != "" {
		panic(msg)
	}
	if contribution < MinContribution || contribution > MaxContribution {
		panic("contribution must be between 1000 ugnot and 1M GNOT")
	}
	list := parseMembers(members)
	if indexOf(list, creator) < 0 {
		panic("include yourself in members")
	}

	c := &Circle{
		ID:           uint64(len(circles) + 1),
		Name:         name,
		Creator:      creator,
		Contribution: contribution,
		Members:      list,
		Round:        1,
		Paid:         make([]bool, len(list)),
		Height:       runtime.ChainHeight(),
	}
	circles = append(circles, c)
	chain.Emit("CircleCreated", "id", idStr(c.ID), "creator", creator.String(), "members", strconv.Itoa(len(list)))
	openRound(cur, c, "")
	return c.ID
}

// Contribute pays your share of the current round. Send exactly the
// circle's contribution in ugnot with the call. The last contribution of a
// round pays the whole pot to that round's recipient.
func Contribute(cur realm, id uint64) {
	member := userOf(cur)
	c := mustGet(id)
	if c.Round > len(c.Members) {
		panic("circle is finished")
	}
	i := indexOf(c.Members, member)
	if i < 0 {
		panic("you are not in this circle")
	}
	if c.Paid[i] {
		panic("you already paid this round")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) != c.Contribution {
		panic("send exactly " + strconv.FormatInt(c.Contribution, 10) + "ugnot")
	}
	c.Paid[i] = true
	held += c.Contribution
	chain.Emit("Contributed", "id", idStr(id), "member", member.String(), "round", strconv.Itoa(c.Round))

	for _, p := range c.Paid {
		if !p {
			return
		}
	}
	payOut(cur, c)
}

// Withdraw takes back your contribution to the current round, before the
// round completes. Nobody's money is stuck if a member never pays.
func Withdraw(cur realm, id uint64) {
	member := userOf(cur)
	c := mustGet(id)
	i := indexOf(c.Members, member)
	if i < 0 || c.Round > len(c.Members) || !c.Paid[i] {
		panic("nothing to withdraw")
	}
	c.Paid[i] = false
	held -= c.Contribution
	send(cur, member, c.Contribution)
	chain.Emit("Withdrawn", "id", idStr(id), "member", member.String(), "round", strconv.Itoa(c.Round))
}

func payOut(cur realm, c *Circle) {
	pot := c.Contribution * int64(len(c.Members))
	to := c.Members[c.Round-1]
	round := strconv.Itoa(c.Round)
	held -= pot
	c.PaidOut += pot
	send(cur, to, pot)
	chain.Emit("PotPaid", "id", idStr(c.ID), "recipient", to.String(), "round", round, "amount", strconv.FormatInt(pot, 10))

	crier.Notify(cross(cur), to, string(notice.Payment),
		clip("You received the "+c.Name+" pot: "+gnot(pot)),
		"Round "+round+" of "+strconv.Itoa(len(c.Members))+".", circleLink(c.ID))

	c.Round++
	c.Paid = make([]bool, len(c.Members))
	if c.Round > len(c.Members) {
		chain.Emit("CircleFinished", "id", idStr(c.ID), "creator", c.Creator.String())
		return
	}
	openRound(cur, c, "Round "+round+" paid "+gnot(pot)+" to "+nameOf(to)+". ")
}

// openRound tells every member the new round is due, with a button that
// opens the Contribute form with the id and amount filled in. It is the only
// notice most members get per round, so it also reports the last payout:
// a member receives len(Members)+1 notices over a whole circle (13 at most),
// under Crier's limit of 20 unread per sender.
func openRound(cur realm, c *Circle, last string) {
	title := clip("Round " + strconv.Itoa(c.Round) + " of " + c.Name + " is due: " + gnot(c.Contribution))
	body := last + "This round's pot goes to " + nameOf(c.Members[c.Round-1]) + "."
	link := notice.ActionLink(selfPath(), "Contribute", "id", idStr(c.ID),
		".send", strconv.FormatInt(c.Contribution, 10)+denom)
	for _, m := range c.Members {
		crier.Notify(cross(cur), m, string(notice.Action), title, body, link)
	}
}

// Get returns a copy of circle `id`, or nil.
func Get(id uint64) *Circle {
	if id == 0 || id > uint64(len(circles)) {
		return nil
	}
	c := *circles[id-1]
	return &c
}

// Held returns the ugnot this realm holds for rounds still collecting.
func Held() int64 { return held }

// --- helpers ---

// userOf returns the wallet calling directly. Contribute reads OriginSend,
// which only describes a payment to this realm when no realm sits between.
func userOf(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call this directly from your wallet")
	}
	return prev.Address()
}

func parseMembers(s string) []address {
	var list []address
	for _, part := range strings.Split(s, ",") {
		// Bech32 parses in either case; store one spelling per account.
		a := address(strings.ToLower(strings.TrimSpace(part)))
		if !a.IsValid() {
			panic("invalid member address: " + strings.TrimSpace(part))
		}
		if indexOf(list, a) >= 0 {
			panic("member listed twice: " + a.String())
		}
		list = append(list, a)
	}
	if len(list) < MinMembers || len(list) > MaxMembers {
		panic("a circle needs 2 to 12 members")
	}
	return list
}

func indexOf(list []address, a address) int {
	for i, m := range list {
		if m == a {
			return i
		}
	}
	return -1
}

func mustGet(id uint64) *Circle {
	if id == 0 || id > uint64(len(circles)) {
		panic("no such circle")
	}
	return circles[id-1]
}

func send(cur realm, to address, amount int64) {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.Coins{{denom, amount}})
}

func selfPath() string { return unsafe.CurrentRealm().PkgPath() }

func circleLink(id uint64) string {
	return notice.LinkFromPkgPath(selfPath()) + ":c/" + idStr(id)
}

func idStr(id uint64) string { return strconv.FormatUint(id, 10) }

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

// gnot formats ugnot as GNOT: 1000000 -> "1 GNOT", 250000 -> "0.25 GNOT".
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
