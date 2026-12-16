// Package circleledger is a rotating savings circle realm.
//
// A circle is the on-chain version of ajo / esusu / ROSCA saving: a fixed
// group contributes the same amount every round, and each round the whole
// pot is paid automatically to the next member in the payout order. Every
// member receives the pot exactly once, then the circle completes.
//
// Contributions are real ugnot attached to the Contribute call and held by
// the realm. The realm only ever sends coins in two ways: the round pot to
// the scheduled recipient, or refunds of the current round's contributions
// if the organizer dissolves the circle. There is no admin withdrawal.
package circleledger

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	denom        = "ugnot"
	minMembers   = 3
	maxMembers   = 24
	maxNameLen   = 64
	maxEvents    = 40
	statusOpen   = "open"
	statusActive = "active"
	statusDone   = "completed"
	statusDead   = "dissolved"
)

type Circle struct {
	ID           int64
	Name         string
	Organizer    address
	Contribution int64 // ugnot per member per round
	MaxMembers   int
	Members      []address
	Names        []string
	Status       string
	Round        int // 0-based; recipient is Members[Round]
	Paid         []address
	PotHeld      int64
	TotalPaidOut int64
}

type MemberStat struct {
	Addr          address
	Contributions int64
	PotsReceived  int64
	UgnotReceived int64
	CirclesDone   int64
}

var (
	circles []Circle
	stats   []MemberStat
	events  []string
)

// ---------- helpers ----------

func caller(cur realm) address {
	return cur.Previous().Address()
}

func cleanName(s string) string {
	s = strings.TrimSpace(s)
	for _, r := range []string{"|", "#", "`", "[", "]", "(", ")", "<", ">", "\n", "\r"} {
		s = strings.ReplaceAll(s, r, "")
	}
	if len(s) > maxNameLen {
		s = s[:maxNameLen]
	}
	return s
}

func noCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("this call takes no coins")
	}
}

// attachedUgnot returns the ugnot sent with a direct user call. The
// IsUserCall check matters: the send envelope is shared along the call
// chain, so it is only trusted when a wallet called this realm directly.
func attachedUgnot(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("contributions must come from a direct wallet call")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("attach exactly the contribution amount in ugnot")
	}
	return sent[0].Amount
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	if to == cur.Address() {
		panic("refusing to pay the realm itself")
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func logEvent(msg string) {
	events = append(events, msg)
	if len(events) > maxEvents {
		events = events[len(events)-maxEvents:]
	}
}

func circleAt(id int64) int {
	if id < 1 || id > int64(len(circles)) {
		panic("no such circle")
	}
	return int(id - 1)
}

func memberIndex(c Circle, who address) int {
	for i, m := range c.Members {
		if m == who {
			return i
		}
	}
	return -1
}

func statIndex(who address) int {
	for i, s := range stats {
		if s.Addr == who {
			return i
		}
	}
	stats = append(stats, MemberStat{Addr: who})
	return len(stats) - 1
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) > 14 {
		return s[:8] + "..." + s[len(s)-4:]
	}
	return s
}

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1000000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

// ---------- write functions ----------

// CreateCircle opens a new circle. The organizer is member #1 and first in
// the payout order. contribution is ugnot per member per round.
func CreateCircle(cur realm, name string, contribution int64, memberCap int) int64 {
	noCoins(cur)
	name = cleanName(name)
	if name == "" {
		panic("circle name is required")
	}
	if contribution <= 0 {
		panic("contribution must be positive")
	}
	if memberCap < minMembers || memberCap > maxMembers {
		panic("maxMembers must be between 3 and 24")
	}
	org := caller(cur)
	id := int64(len(circles) + 1)
	circles = append(circles, Circle{
		ID:           id,
		Name:         name,
		Organizer:    org,
		Contribution: contribution,
		MaxMembers:   memberCap,
		Members:      []address{org},
		Names:        []string{"organizer"},
		Status:       statusOpen,
	})
	logEvent("Circle #" + strconv.FormatInt(id, 10) + " '" + name + "' opened by " + shortAddr(org))
	return id
}

// JoinCircle adds the caller to an open circle. Join order is payout order.
func JoinCircle(cur realm, id int64, displayName string) int {
	noCoins(cur)
	i := circleAt(id)
	c := circles[i]
	if c.Status != statusOpen {
		panic("circle is not open for joining")
	}
	who := caller(cur)
	if memberIndex(c, who) >= 0 {
		panic("already a member")
	}
	if len(c.Members) >= c.MaxMembers {
		panic("circle is full")
	}
	displayName = cleanName(displayName)
	if displayName == "" {
		displayName = "member"
	}
	c.Members = append(c.Members, who)
	c.Names = append(c.Names, displayName)
	circles[i] = c
	logEvent(shortAddr(who) + " joined circle #" + strconv.FormatInt(id, 10) + " at position " + strconv.Itoa(len(c.Members)))
	return len(c.Members)
}

// LeaveCircle removes the caller from an open (not yet started) circle.
func LeaveCircle(cur realm, id int64) {
	noCoins(cur)
	i := circleAt(id)
	c := circles[i]
	if c.Status != statusOpen {
		panic("cannot leave after the circle starts")
	}
	who := caller(cur)
	if who == c.Organizer {
		panic("organizer must dissolve instead of leaving")
	}
	idx := memberIndex(c, who)
	if idx < 0 {
		panic("not a member")
	}
	c.Members = append(c.Members[:idx], c.Members[idx+1:]...)
	c.Names = append(c.Names[:idx], c.Names[idx+1:]...)
	circles[i] = c
	logEvent(shortAddr(who) + " left circle #" + strconv.FormatInt(id, 10))
}

// StartCircle locks the roster and payout order and begins round 1.
func StartCircle(cur realm, id int64) {
	noCoins(cur)
	i := circleAt(id)
	c := circles[i]
	if caller(cur) != c.Organizer {
		panic("only the organizer can start the circle")
	}
	if c.Status != statusOpen {
		panic("circle is not open")
	}
	if len(c.Members) < minMembers {
		panic("need at least 3 members to start")
	}
	c.Status = statusActive
	c.Round = 0
	circles[i] = c
	logEvent("Circle #" + strconv.FormatInt(id, 10) + " started with " + strconv.Itoa(len(c.Members)) + " members")
}

// Contribute pays the caller's share for the current round. Attach exactly
// the circle's contribution in ugnot. When the last member pays, the whole
// pot is sent to this round's recipient in the same transaction.
func Contribute(cur realm, id int64) string {
	amount := attachedUgnot(cur)
	i := circleAt(id)
	c := circles[i]
	if c.Status != statusActive {
		panic("circle is not active")
	}
	if amount != c.Contribution {
		panic("contribution must be exactly " + strconv.FormatInt(c.Contribution, 10) + "ugnot")
	}
	who := caller(cur)
	if memberIndex(c, who) < 0 {
		panic("not a member of this circle")
	}
	for _, p := range c.Paid {
		if p == who {
			panic("already contributed this round")
		}
	}
	c.Paid = append(c.Paid, who)
	c.PotHeld += amount
	si := statIndex(who)
	stats[si].Contributions++

	if len(c.Paid) < len(c.Members) {
		circles[i] = c
		return "contributed; " + strconv.Itoa(len(c.Paid)) + "/" + strconv.Itoa(len(c.Members)) + " paid this round"
	}

	// Round complete: pay the pot to the scheduled recipient.
	recipient := c.Members[c.Round]
	pot := c.PotHeld
	c.PotHeld = 0
	c.Paid = nil
	c.TotalPaidOut += pot
	ri := statIndex(recipient)
	stats[ri].PotsReceived++
	stats[ri].UgnotReceived += pot
	roundDone := c.Round + 1
	c.Round++
	if c.Round >= len(c.Members) {
		c.Status = statusDone
		for _, m := range c.Members {
			mi := statIndex(m)
			stats[mi].CirclesDone++
		}
	}
	circles[i] = c
	pay(cur, recipient, pot)
	logEvent("Circle #" + strconv.FormatInt(id, 10) + " round " + strconv.Itoa(roundDone) + ": pot of " + gnot(pot) + " paid to " + shortAddr(recipient))
	if c.Status == statusDone {
		return "pot paid to " + string(recipient) + "; circle completed"
	}
	return "pot paid to " + string(recipient) + "; round " + strconv.Itoa(c.Round+1) + " begins"
}

// DissolveCircle ends a circle early. Any contributions already paid into
// the current round are refunded to the members who paid them. Completed
// rounds are final and are not touched.
func DissolveCircle(cur realm, id int64) string {
	noCoins(cur)
	i := circleAt(id)
	c := circles[i]
	if caller(cur) != c.Organizer {
		panic("only the organizer can dissolve the circle")
	}
	if c.Status == statusDone || c.Status == statusDead {
		panic("circle already finished")
	}
	refunds := c.Paid
	amount := c.Contribution
	c.Paid = nil
	c.PotHeld = 0
	c.Status = statusDead
	circles[i] = c
	for _, m := range refunds {
		pay(cur, m, amount)
	}
	logEvent("Circle #" + strconv.FormatInt(id, 10) + " dissolved; " + strconv.Itoa(len(refunds)) + " contribution(s) refunded")
	return "dissolved; refunded " + strconv.Itoa(len(refunds)) + " member(s)"
}

// ---------- read functions ----------

func CircleCount() int64 { return int64(len(circles)) }

func Stats() string {
	active, done, paidOut := 0, 0, int64(0)
	for _, c := range circles {
		if c.Status == statusActive {
			active++
		}
		if c.Status == statusDone {
			done++
		}
		paidOut += c.TotalPaidOut
	}
	return "circles=" + strconv.Itoa(len(circles)) +
		" active=" + strconv.Itoa(active) +
		" completed=" + strconv.Itoa(done) +
		" totalPaidOut=" + gnot(paidOut)
}

func MemberInfo(who address) string {
	for _, s := range stats {
		if s.Addr == who {
			return "contributions=" + strconv.FormatInt(s.Contributions, 10) +
				" potsReceived=" + strconv.FormatInt(s.PotsReceived, 10) +
				" received=" + gnot(s.UgnotReceived) +
				" circlesCompleted=" + strconv.FormatInt(s.CirclesDone, 10)
		}
	}
	return "no activity yet"
}

// ---------- Render (gnoweb UI) ----------

func Render(path string) string {
	if strings.HasPrefix(path, "circle/") {
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "circle/"), 10, 64)
		if err != nil || id < 1 || id > int64(len(circles)) {
			return "# Circle not found\n\n[Back to all circles](.)"
		}
		return renderCircle(circles[id-1])
	}
	if path == "how" {
		return renderHow()
	}
	return renderIndex()
}

func renderIndex() string {
	var b strings.Builder
	b.WriteString("# CircleLedger\n\n")
	b.WriteString("Rotating savings circles (ajo / esusu) with escrowed contributions and automatic pot payout. ")
	b.WriteString("Everyone contributes the same amount each round; each round one member takes the whole pot; everyone takes it exactly once.\n\n")
	b.WriteString(Stats() + "\n\n")
	b.WriteString("[How it works](how)\n\n")
	if len(circles) == 0 {
		b.WriteString("No circles yet. Create the first one from the Actions tab: `CreateCircle(name, contributionUgnot, maxMembers)`.\n")
		return b.String()
	}
	b.WriteString("## Circles\n\n")
	b.WriteString("| # | Name | Status | Members | Per round | Pot | Round |\n")
	b.WriteString("|---|------|--------|---------|-----------|-----|-------|\n")
	for _, c := range circles {
		pot := c.Contribution * int64(len(c.Members))
		round := "-"
		if c.Status == statusActive {
			round = strconv.Itoa(c.Round+1) + "/" + strconv.Itoa(len(c.Members))
		}
		b.WriteString("| " + strconv.FormatInt(c.ID, 10) +
			" | [" + c.Name + "](circle/" + strconv.FormatInt(c.ID, 10) + ")" +
			" | " + c.Status +
			" | " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) +
			" | " + gnot(c.Contribution) +
			" | " + gnot(pot) +
			" | " + round + " |\n")
	}
	if len(events) > 0 {
		b.WriteString("\n## Recent activity\n\n")
		for j := len(events) - 1; j >= 0; j-- {
			b.WriteString("- " + events[j] + "\n")
		}
	}
	return b.String()
}

func renderCircle(c Circle) string {
	var b strings.Builder
	b.WriteString("# " + c.Name + "\n\n")
	b.WriteString("- Status: **" + c.Status + "**\n")
	b.WriteString("- Contribution: **" + gnot(c.Contribution) + "** per member per round\n")
	b.WriteString("- Pot each round: **" + gnot(c.Contribution*int64(len(c.Members))) + "**\n")
	b.WriteString("- Organizer: `" + string(c.Organizer) + "`\n")
	if c.Status == statusActive {
		b.WriteString("- Current round: **" + strconv.Itoa(c.Round+1) + " of " + strconv.Itoa(len(c.Members)) + "**")
		b.WriteString(" — pot goes to **" + c.Names[c.Round] + "** (`" + shortAddr(c.Members[c.Round]) + "`)\n")
		b.WriteString("- Paid this round: **" + strconv.Itoa(len(c.Paid)) + "/" + strconv.Itoa(len(c.Members)) + "**\n")
	}
	b.WriteString("\n## Payout order\n\n")
	b.WriteString("| Position | Member | Address | This round |\n")
	b.WriteString("|----------|--------|---------|------------|\n")
	for idx, m := range c.Members {
		mark := ""
		if c.Status == statusActive {
			paid := false
			for _, p := range c.Paid {
				if p == m {
					paid = true
				}
			}
			if paid {
				mark = "paid"
			} else {
				mark = "waiting"
			}
			if idx == c.Round {
				mark += " · receives pot"
			}
			if idx < c.Round {
				mark += " · already received"
			}
		}
		b.WriteString("| " + strconv.Itoa(idx+1) + " | " + c.Names[idx] + " | `" + shortAddr(m) + "` | " + mark + " |\n")
	}
	b.WriteString("\n## Actions\n\n")
	b.WriteString("Use the Actions tab (or gnokey): `JoinCircle`, `StartCircle`, `Contribute` (attach exactly " +
		strconv.FormatInt(c.Contribution, 10) + "ugnot), `LeaveCircle`, `DissolveCircle`.\n\n")
	b.WriteString("[Back to all circles](.)")
	return b.String()
}

func renderHow() string {
	return "# How CircleLedger works\n\n" +
		"1. **Create** a circle with a fixed contribution and member cap. The organizer is first in the payout order.\n" +
		"2. **Join** while the circle is open. Join order is payout order, visible to everyone before anyone pays.\n" +
		"3. **Start** locks the roster. From then on nobody can join or leave.\n" +
		"4. **Contribute** each round by attaching exactly the contribution in ugnot. Coins sit in the realm, not with the organizer.\n" +
		"5. When the last member pays, the **whole pot is sent automatically** to that round's recipient in the same transaction.\n" +
		"6. After every member has received once, the circle completes. Member contribution and payout history stays public.\n\n" +
		"Safety: contributions only from direct wallet calls, exact amounts only, no admin withdrawal, and dissolving refunds the current round to whoever paid it.\n\n" +
		"[Back to all circles](.)"
}
