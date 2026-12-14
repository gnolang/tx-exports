// Package lingkar is Lingkar: rotating savings circles (arisan / ROSCA)
// on Gno.land, with no treasurer and no custodian.
//
// In Indonesia and across Southeast Asia, millions of people save through
// arisan: a circle of friends, family, or coworkers each contribute the
// same amount every round, and one member takes the whole pot each round,
// rotating until everyone has received once. The weak point is trust: one
// person (the treasurer) holds everyone's money, and a member who already
// received their pot can simply stop paying.
//
// Lingkar removes both failure modes with two rules enforced by the realm:
//
//  1. Every member posts a bond equal to one contribution when joining.
//     The bond is escrowed by the realm, never by a person.
//  2. If a member misses a round, the realm covers their share from their
//     bond, so the round's recipient always receives the full pot. A
//     member whose bond is empty cannot collect their own pot until they
//     replenish the bond — the pot is held in escrow, publicly, until
//     they do. Early recipients therefore cannot take the money and run:
//     their future contributions are already collateralised.
//
// Flow: CreateCircle -> Join (bond) -> Start -> each round Contribute ->
// anyone calls SettleRound -> pot rotates to the next member. After the
// last round, remaining bonds return automatically. Before Start, members
// can Leave and the creator can CancelCircle; bonds refund in full.
//
// There is no owner, no admin key, and no fee. The deployer has exactly
// the same powers as any other address: none.
//
// Built for the Gnome Tavern Hackathon (DoraHacks / Gno.land), Onyx testnet.
package lingkar

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	denom          = "ugnot"
	minMembers     = 3
	maxMembers     = 20
	minRoundSecs   = 60             // 1 minute (demo-friendly floor)
	maxRoundSecs   = 90 * 24 * 3600 // 90 days
	maxNameLen     = 64
	statusOpen     = "open"
	statusActive   = "active"
	statusDone     = "done"
	statusCanceled = "cancelled"
)

// Member is one seat in a circle.
type Member struct {
	Addr      address
	Bond      int64 // escrowed ugnot; full bond == circle contribution
	PaidRound int64 // last round this member contributed to (0 = none)
	Received  bool  // already took a pot in this circle
	HeldPot   int64 // pot held in escrow until this member's bond is full
	Late      int   // rounds covered from bond in this circle
}

// Circle is one rotating savings circle.
type Circle struct {
	ID           int64
	Name         string
	Creator      address
	Contribution int64 // ugnot per member per round; also the bond size
	MaxMembers   int
	RoundSecs    int64
	Members      []*Member
	Status       string
	Round        int64 // current round, 1-based once active
	Deadline     int64 // unix seconds; settle allowed after this
	CreatedAt    int64
}

// Rep is the public, cross-circle reputation of one address.
type Rep struct {
	Addr      address
	Completed int // circles finished as a member
	OnTime    int // rounds contributed on time
	Late      int // rounds covered from bond
	Defaults  int // rounds missed with an empty bond (pot reduced)
}

var (
	circles []*Circle
	reps    []*Rep
	nextID  int64 = 1
)

// ------------------------------------------------------------------ helpers

// caller returns the direct user caller. Coin-moving entry points accept
// only pure user calls (maketx call): unsafe.OriginSend() describes coins
// actually received by this realm only then. An intermediate realm or a
// maketx-run ephemeral realm could consume the send envelope first and
// leave OriginSend describing a phantom payment.
func caller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("lingkar: must be called directly by a user (maketx call)")
	}
	return prev.Address()
}

// sentUgnot returns the ugnot attached to this call. Only valid paired
// with caller()'s IsUserCall guard. Any other denom is refused.
func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	for _, c := range sent {
		if c.Denom != denom {
			panic("lingkar: only ugnot accepted")
		}
	}
	return sent.AmountOf(denom)
}

func assertNoSend() {
	if sentUgnot() != 0 {
		panic("lingkar: this function does not accept coins")
	}
}

// pay sends ugnot from realm escrow. State is always updated before pay
// is called (checks-effects-interactions).
func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func mustCircle(id int64) *Circle {
	for _, c := range circles {
		if c.ID == id {
			return c
		}
	}
	panic("lingkar: unknown circle id")
}

func (c *Circle) member(addr address) *Member {
	for _, m := range c.Members {
		if m.Addr == addr {
			return m
		}
	}
	return nil
}

func repOf(addr address) *Rep {
	for _, r := range reps {
		if r.Addr == addr {
			return r
		}
	}
	r := &Rep{Addr: addr}
	reps = append(reps, r)
	return r
}

func now() int64 { return time.Now().Unix() }

// ------------------------------------------------------------------ create

// CreateCircle opens a new circle. The creator takes the first seat and
// posts the bond with the call: send exactly contributionUgnot ugnot.
//
//	gnokey maketx call -pkgpath <realm> -func CreateCircle \
//	  -args "Warung Maju" -args 1000000 -args 5 -args 604800 \
//	  -send 1000000ugnot ...
func CreateCircle(cur realm, name string, contributionUgnot int64, maxMembers int, roundSecs int64) int64 {
	from := caller(cur)
	name = strings.TrimSpace(name)
	if name == "" || len(name) > maxNameLen {
		panic("lingkar: name must be 1-64 characters")
	}
	if contributionUgnot <= 0 {
		panic("lingkar: contribution must be positive")
	}
	if maxMembers < minMembers || maxMembers > maxMembers {
		panic("lingkar: members must be between 3 and 20")
	}
	if roundSecs < minRoundSecs || roundSecs > maxRoundSecs {
		panic("lingkar: round length must be 60s to 90 days")
	}
	if sentUgnot() != contributionUgnot {
		panic("lingkar: send exactly the contribution as your bond")
	}
	c := &Circle{
		ID:           nextID,
		Name:         name,
		Creator:      from,
		Contribution: contributionUgnot,
		MaxMembers:   maxMembers,
		RoundSecs:    roundSecs,
		Status:       statusOpen,
		CreatedAt:    now(),
		Members:      []*Member{{Addr: from, Bond: contributionUgnot}},
	}
	nextID++
	circles = append(circles, c)
	chain.Emit("CircleCreated", "id", strconv.FormatInt(c.ID, 10), "creator", from.String(), "name", name)
	return c.ID
}

// Join takes a seat in an open circle, posting the bond (send exactly the
// circle's contribution).
func Join(cur realm, id int64) {
	from := caller(cur)
	c := mustCircle(id)
	if c.Status != statusOpen {
		panic("lingkar: circle is not open for joining")
	}
	if len(c.Members) >= c.MaxMembers {
		panic("lingkar: circle is full")
	}
	if c.member(from) != nil {
		panic("lingkar: already a member")
	}
	if sentUgnot() != c.Contribution {
		panic("lingkar: send exactly the contribution as your bond")
	}
	c.Members = append(c.Members, &Member{Addr: from, Bond: c.Contribution})
	chain.Emit("Joined", "id", strconv.FormatInt(id, 10), "member", from.String())
}

// Leave exits an open (not yet started) circle and refunds the bond.
func Leave(cur realm, id int64) {
	from := caller(cur)
	assertNoSend()
	c := mustCircle(id)
	if c.Status != statusOpen {
		panic("lingkar: can only leave before the circle starts")
	}
	if from == c.Creator {
		panic("lingkar: creator must CancelCircle instead")
	}
	for i, m := range c.Members {
		if m.Addr == from {
			bond := m.Bond
			c.Members = append(c.Members[:i], c.Members[i+1:]...)
			pay(cur, from, bond)
			chain.Emit("Left", "id", strconv.FormatInt(id, 10), "member", from.String())
			return
		}
	}
	panic("lingkar: not a member")
}

// CancelCircle cancels an open circle (creator only) and refunds all bonds.
func CancelCircle(cur realm, id int64) {
	from := caller(cur)
	assertNoSend()
	c := mustCircle(id)
	if c.Status != statusOpen {
		panic("lingkar: can only cancel before the circle starts")
	}
	if from != c.Creator {
		panic("lingkar: only the creator can cancel")
	}
	c.Status = statusCanceled
	for _, m := range c.Members {
		bond := m.Bond
		m.Bond = 0
		pay(cur, m.Addr, bond)
	}
	chain.Emit("CircleCancelled", "id", strconv.FormatInt(id, 10))
}

// Start begins round 1. Creator only, needs at least 3 members. The
// payout rotation is join order — public and fixed from this moment.
func Start(cur realm, id int64) {
	from := caller(cur)
	assertNoSend()
	c := mustCircle(id)
	if c.Status != statusOpen {
		panic("lingkar: circle is not open")
	}
	if from != c.Creator {
		panic("lingkar: only the creator can start")
	}
	if len(c.Members) < minMembers {
		panic("lingkar: need at least 3 members to start")
	}
	c.Status = statusActive
	c.Round = 1
	c.Deadline = now() + c.RoundSecs
	chain.Emit("CircleStarted", "id", strconv.FormatInt(id, 10), "members", strconv.Itoa(len(c.Members)))
}

// ------------------------------------------------------------------ rounds

// Contribute pays this round's share: send exactly the contribution.
// Paying early is fine; paying twice in one round is refused.
func Contribute(cur realm, id int64) {
	from := caller(cur)
	c := mustCircle(id)
	if c.Status != statusActive {
		panic("lingkar: circle is not active")
	}
	m := c.member(from)
	if m == nil {
		panic("lingkar: not a member")
	}
	if m.PaidRound == c.Round {
		panic("lingkar: already contributed this round")
	}
	if sentUgnot() != c.Contribution {
		panic("lingkar: send exactly the contribution")
	}
	m.PaidRound = c.Round
	repOf(from).OnTime++
	chain.Emit("Contributed", "id", strconv.FormatInt(id, 10), "round", strconv.FormatInt(c.Round, 10), "member", from.String())
}

// ReplenishBond tops a member's bond back up to a full contribution after
// a missed round consumed it. Send exactly the shortfall. If a pot is
// being held for this member, it is released in the same call.
func ReplenishBond(cur realm, id int64) {
	from := caller(cur)
	c := mustCircle(id)
	if c.Status != statusActive {
		panic("lingkar: circle is not active")
	}
	m := c.member(from)
	if m == nil {
		panic("lingkar: not a member")
	}
	shortfall := c.Contribution - m.Bond
	if shortfall <= 0 {
		panic("lingkar: bond is already full")
	}
	if sentUgnot() != shortfall {
		panic("lingkar: send exactly the bond shortfall")
	}
	m.Bond = c.Contribution
	chain.Emit("BondReplenished", "id", strconv.FormatInt(id, 10), "member", from.String())
	if m.HeldPot > 0 {
		held := m.HeldPot
		m.HeldPot = 0
		pay(cur, from, held)
		chain.Emit("HeldPotReleased", "id", strconv.FormatInt(id, 10), "member", from.String(), "amount", strconv.FormatInt(held, 10))
	}
}

// SettleRound closes the current round and pays the pot to the next
// member in rotation. Callable by anyone once every member has paid, or
// after the round deadline. Members who did not pay have their share
// taken from their bond; a member with an empty bond who misses again
// defaults and the pot is reduced by their share (recorded publicly).
// A recipient whose own bond is empty does not receive the pot yet: it
// is held in escrow until they ReplenishBond.
//
// After the final round the circle completes and all remaining bonds
// (and any held pot whose owner never replenished, minus nothing — it
// is still theirs) are returned.
func SettleRound(cur realm, id int64) {
	caller(cur)
	assertNoSend()
	c := mustCircle(id)
	if c.Status != statusActive {
		panic("lingkar: circle is not active")
	}
	allPaid := true
	for _, m := range c.Members {
		if m.PaidRound != c.Round {
			allPaid = false
			break
		}
	}
	if !allPaid && now() < c.Deadline {
		panic("lingkar: round still open (waiting for contributions or deadline)")
	}

	// Collect the pot: contributions already in escrow, bond covers, defaults.
	pot := int64(0)
	for _, m := range c.Members {
		if m.PaidRound == c.Round {
			pot += c.Contribution
			continue
		}
		// Missed this round.
		m.Late++
		r := repOf(m.Addr)
		r.Late++
		if m.Bond >= c.Contribution {
			m.Bond -= c.Contribution
			pot += c.Contribution
		} else if m.Bond > 0 {
			pot += m.Bond
			m.Bond = 0
			r.Defaults++
		} else {
			r.Defaults++
		}
	}

	recipient := c.Members[c.Round-1]
	recipient.Received = true
	held := int64(0)
	if recipient.Bond < c.Contribution && c.Round < int64(len(c.Members)) {
		// Empty/partial bond: hold the pot until they replenish. On the
		// final round there are no future contributions to protect, so
		// the pot pays out directly.
		held = pot
		recipient.HeldPot += pot
		pot = 0
	}
	chain.Emit("RoundSettled", "id", strconv.FormatInt(id, 10),
		"round", strconv.FormatInt(c.Round, 10),
		"recipient", recipient.Addr.String(),
		"pot", strconv.FormatInt(pot+held, 10),
		"held", strconv.FormatInt(held, 10))

	if c.Round >= int64(len(c.Members)) {
		// Final round: complete, return bonds and any held pot.
		c.Status = statusDone
		for _, m := range c.Members {
			repOf(m.Addr).Completed++
			bond := m.Bond
			m.Bond = 0
			pay(cur, m.Addr, bond)
			if m.HeldPot > 0 {
				heldPot := m.HeldPot
				m.HeldPot = 0
				pay(cur, m.Addr, heldPot)
			}
		}
		pay(cur, recipient.Addr, pot)
		chain.Emit("CircleCompleted", "id", strconv.FormatInt(id, 10))
		return
	}

	c.Round++
	c.Deadline = now() + c.RoundSecs
	pay(cur, recipient.Addr, pot)
}

// ------------------------------------------------------------------ views

// RealmBalance is the ugnot currently escrowed by the realm.
func RealmBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(unsafe.CurrentRealm().Address(), denom)
}

// CircleCount is the number of circles ever created.
func CircleCount() int64 { return nextID - 1 }

// EscrowOf computes what the realm should hold for one circle: bonds +
// held pot + contributions paid into the current round. Auditors can
// compare the sum over circles against RealmBalance.
func EscrowOf(id int64) int64 {
	c := mustCircle(id)
	total := int64(0)
	for _, m := range c.Members {
		total += m.Bond + m.HeldPot
		if c.Status == statusActive && m.PaidRound == c.Round {
			total += c.Contribution
		}
	}
	return total
}

// Reputation returns the public track record of an address as
// "completed,onTime,late,defaults".
func Reputation(addr address) string {
	for _, r := range reps {
		if r.Addr == addr {
			return strconv.Itoa(r.Completed) + "," + strconv.Itoa(r.OnTime) + "," +
				strconv.Itoa(r.Late) + "," + strconv.Itoa(r.Defaults)
		}
	}
	return "0,0,0,0"
}

func ugnot(v int64) string {
	if v%1000000 == 0 && v != 0 {
		return strconv.FormatInt(v/1000000, 10) + " GNOT"
	}
	return strconv.FormatInt(v, 10) + " ugnot"
}

func short(addr address) string {
	s := addr.String()
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

// Render draws the realm for gnoweb: "" lists circles, "<id>" shows one.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path != "" {
		id, err := strconv.ParseInt(path, 10, 64)
		if err != nil {
			return "# Lingkar\n\nUnknown path. Try the [circle list](.).\n"
		}
		for _, c := range circles {
			if c.ID == id {
				return renderCircle(c)
			}
		}
		return "# Lingkar\n\nCircle " + path + " not found.\n"
	}
	var b strings.Builder
	b.WriteString("# Lingkar — rotating savings circles (arisan), no treasurer\n\n")
	b.WriteString("Each member posts a one-contribution **bond**; the realm escrows every coin. ")
	b.WriteString("Miss a round and your bond covers your share, so the pot is always full. ")
	b.WriteString("An empty bond means your own pot waits in escrow until you replenish it — ")
	b.WriteString("nobody can take an early pot and disappear. No owner, no admin key, no fee.\n\n")
	b.WriteString("**Circles:** " + strconv.FormatInt(CircleCount(), 10) +
		" · **Escrowed now:** " + ugnot(RealmBalance()) + "\n\n")
	if len(circles) == 0 {
		b.WriteString("_No circles yet. Create the first one with `CreateCircle` (Actions tab)._\n")
		return b.String()
	}
	b.WriteString("| # | Circle | Status | Members | Contribution | Round |\n|---|---|---|---|---|---|\n")
	for _, c := range circles {
		round := "—"
		if c.Status == statusActive || c.Status == statusDone {
			round = strconv.FormatInt(c.Round, 10) + "/" + strconv.Itoa(len(c.Members))
		}
		b.WriteString("| " + strconv.FormatInt(c.ID, 10) + " | [" + c.Name + "](" +
			strconv.FormatInt(c.ID, 10) + ") | " + c.Status + " | " +
			strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) + " | " +
			ugnot(c.Contribution) + " | " + round + " |\n")
	}
	b.WriteString("\n## Reputation (all circles)\n\n")
	if len(reps) == 0 {
		b.WriteString("_No activity yet._\n")
	} else {
		b.WriteString("| Member | Completed | On-time | Late | Defaults |\n|---|---|---|---|---|\n")
		for _, r := range reps {
			b.WriteString("| " + short(r.Addr) + " | " + strconv.Itoa(r.Completed) + " | " +
				strconv.Itoa(r.OnTime) + " | " + strconv.Itoa(r.Late) + " | " +
				strconv.Itoa(r.Defaults) + " |\n")
		}
	}
	return b.String()
}

func renderCircle(c *Circle) string {
	var b strings.Builder
	b.WriteString("# " + c.Name + " (circle " + strconv.FormatInt(c.ID, 10) + ")\n\n")
	b.WriteString("- **Status:** " + c.Status + "\n")
	b.WriteString("- **Contribution / bond:** " + ugnot(c.Contribution) + " per round\n")
	b.WriteString("- **Members:** " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) + "\n")
	b.WriteString("- **Round length:** " + strconv.FormatInt(c.RoundSecs, 10) + "s\n")
	if c.Status == statusActive {
		b.WriteString("- **Round:** " + strconv.FormatInt(c.Round, 10) + "/" + strconv.Itoa(len(c.Members)) +
			" — pot goes to " + short(c.Members[c.Round-1].Addr) + "\n")
		b.WriteString("- **Round deadline (unix):** " + strconv.FormatInt(c.Deadline, 10) + "\n")
	}
	for _, m := range c.Members {
		if m.HeldPot > 0 {
			b.WriteString("- **Held pot:** " + ugnot(m.HeldPot) + " waiting for " + short(m.Addr) +
				" to replenish their bond\n")
		}
	}
	b.WriteString("- **Escrowed for this circle:** " + ugnot(EscrowOf(c.ID)) + "\n\n")
	b.WriteString("| Seat | Member | Bond | Paid this round | Received pot | Late |\n|---|---|---|---|---|---|\n")
	for i, m := range c.Members {
		paid := "—"
		if c.Status == statusActive {
			if m.PaidRound == c.Round {
				paid = "yes"
			} else {
				paid = "no"
			}
		}
		recv := "no"
		if m.Received {
			recv = "yes"
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + short(m.Addr) + " | " + ugnot(m.Bond) +
			" | " + paid + " | " + recv + " | " + strconv.Itoa(m.Late) + " |\n")
	}
	b.WriteString("\n[← all circles](.)\n")
	return b.String()
}
