// Package arisancircle is Arisan Circle: an on-chain rotating savings
// circle (arisan) realm for Gno.land.
//
// How an arisan works: a fixed group of members each contributes the same
// amount every round. Each round the whole pot goes to one member, chosen
// by draw, and every member wins exactly once. After as many rounds as
// there are members, everyone has received the pot once and contributed
// the same total — the circle is a zero-interest rotating loan/savings
// club, run here entirely by realm code instead of a trusted organizer.
//
// Flow:
//  1. CreateCircle(name, contributionUgnot, maxMembers) — creator is the
//     organizer and automatically the first member.
//  2. JoinCircle(id) — other members join while the circle is open.
//  3. StartCircle(id) — organizer locks membership (>= 2 members). The
//     draw seed is fixed at this moment from the member list, so nobody
//     (including the organizer) can change the draw order afterwards.
//  4. Contribute(id) with exactly contributionUgnot attached (-send).
//     When every member has paid for the round, the round is ready.
//  5. DrawWinner(id) — anyone may call it once the round is fully paid.
//     It picks the round's winner deterministically from the seed,
//     excluding members who already won, and pays the whole pot to them.
//  6. Repeat 4–5. After the last round the circle is finished.
//
// If a member stops paying mid-circle, the organizer can CancelCircle:
// contributions already paid into the *current* (incomplete) round are
// refunded in full; past rounds' payouts stand. Before start, cancelling
// is free because no funds are held yet.
//
// Draw honesty note: the draw is deterministic pseudo-randomness seeded
// at start (FNV-1a + xorshift over the member list, circle name and
// start height). The full winning order is therefore computable by
// anyone once the circle starts — that is a deliberate trade-off for an
// arisan: the order is provably fixed and cannot be rigged after start,
// at the cost of not being a surprise. It is NOT a VRF and must not be
// reused for gambling where unpredictability matters.
//
// Money safety: payable entry points require a direct user call
// (cur.Previous().IsUserCall()) before reading unsafe.OriginSend(), so
// coins reported by the origin envelope are coins this realm actually
// received. Non-payable entry points reject attached coins so nothing
// can be stranded in the realm by accident.
package arisancircle

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// RealmPath is the on-chain path this realm is deployed at. It embeds the
// deployer address; if you deploy your own copy, update this constant and
// gnomod.toml to your address.
const RealmPath = "gno.land/r/g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d/arisancircle"

// Denom is the native coin denomination (1 GNOT = 1,000,000 ugnot).
const Denom = "ugnot"

// Circle status values returned by CircleStatus.
const (
	StatusOpen      = 0 // accepting members, not started
	StatusActive    = 1 // rounds in progress
	StatusFinished  = 2 // every member has won once
	StatusCancelled = 3 // cancelled by organizer (current round refunded)
)

const (
	minMembers      = 2
	maxMembersCap   = 50
	minContribution = 1000          // 0.001 GNOT
	maxContribution = 1000000000000 // 1,000,000 GNOT
	maxNameLen      = 64
	ugnotPerGnot    = 1000000
)

type circle struct {
	id           int
	name         string
	creator      address
	contribution int64 // ugnot per member per round
	maxMembers   int
	members      []address
	status       int
	round        int       // current round, 1-indexed once active
	paid         []bool    // per-member: paid current round?
	winners      []address // winners[i] won round i+1
	payouts      []int64   // payouts[i] = pot paid in round i+1
	seed         uint64    // fixed at StartCircle
	startHeight  int64
}

var (
	circles []*circle
	nextID  int
)

// ---------- helpers ----------

func mustCurrent(cur realm) {
	if !cur.IsCurrent() {
		panic("arisancircle: invalid realm capability")
	}
}

// rejectCoins panics if the caller attached any coins to a non-payable call.
func rejectCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic("arisancircle: this function does not accept coins; do not attach -send")
	}
}

func getCircle(id int) *circle {
	if id < 1 || id > len(circles) {
		panic("arisancircle: circle not found")
	}
	c := circles[id-1]
	if c == nil {
		panic("arisancircle: circle not found")
	}
	return c
}

func (c *circle) memberIndex(addr address) int {
	for i, m := range c.members {
		if m == addr {
			return i
		}
	}
	return -1
}

func (c *circle) hasWon(addr address) bool {
	for _, w := range c.winners {
		if w == addr {
			return true
		}
	}
	return false
}

func (c *circle) paidCount() int {
	n := 0
	for _, p := range c.paid {
		if p {
			n++
		}
	}
	return n
}

// pot is the full round payout: every member's contribution.
func (c *circle) pot() int64 {
	return c.contribution * int64(len(c.members))
}

func sendUgnot(cur realm, to address, amount int64) {
	if amount <= 0 {
		panic("arisancircle: amount must be positive")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(Denom, amount)})
}

// fnv1a is a small deterministic string hash (FNV-1a 64-bit).
func fnv1a(h uint64, s string) uint64 {
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 1099511628211
	}
	return h
}

// xorshift64 mixes the seed so consecutive rounds draw independently.
func xorshift64(x uint64) uint64 {
	x ^= x << 13
	x ^= x >> 7
	x ^= x << 17
	return x
}

// drawIndex picks the winner for the current round among members who have
// not won yet. Pure function of the seed fixed at start + round number.
func (c *circle) drawWinner() address {
	var remaining []address
	for _, m := range c.members {
		if !c.hasWon(m) {
			remaining = append(remaining, m)
		}
	}
	if len(remaining) == 0 {
		panic("arisancircle: no members left to draw")
	}
	h := xorshift64(c.seed ^ (uint64(c.round) * 0x9E3779B97F4A7C15))
	return remaining[int(h%uint64(len(remaining)))]
}

// ---------- entry points ----------

// CreateCircle opens a new circle. The caller becomes organizer and first
// member. contributionUgnot is what every member pays each round;
// maxMembers caps the group size (2–50). Returns the circle id.
func CreateCircle(cur realm, name string, contributionUgnot int64, maxMembers int) int {
	mustCurrent(cur)
	rejectCoins()
	name = strings.TrimSpace(name)
	if name == "" || len(name) > maxNameLen {
		panic("arisancircle: name must be 1-64 characters")
	}
	if contributionUgnot < minContribution || contributionUgnot > maxContribution {
		panic("arisancircle: contribution must be between 1000 and 1000000000000 ugnot")
	}
	if maxMembers < minMembers || maxMembers > maxMembersCap {
		panic("arisancircle: maxMembers must be between 2 and 50")
	}
	creator := cur.Previous().Address()
	nextID++
	c := &circle{
		id:           nextID,
		name:         name,
		creator:      creator,
		contribution: contributionUgnot,
		maxMembers:   maxMembers,
		members:      []address{creator},
		status:       StatusOpen,
	}
	circles = append(circles, c)
	return c.id
}

// JoinCircle adds the caller as a member of an open circle.
func JoinCircle(cur realm, id int) {
	mustCurrent(cur)
	rejectCoins()
	c := getCircle(id)
	if c.status != StatusOpen {
		panic("arisancircle: circle is not open for joining")
	}
	caller := cur.Previous().Address()
	if c.memberIndex(caller) >= 0 {
		panic("arisancircle: already a member of this circle")
	}
	if len(c.members) >= c.maxMembers {
		panic("arisancircle: circle is full")
	}
	c.members = append(c.members, caller)
}

// StartCircle locks membership and begins round 1. Organizer only.
// The draw seed is fixed here from the final member list.
func StartCircle(cur realm, id int) {
	mustCurrent(cur)
	rejectCoins()
	c := getCircle(id)
	if cur.Previous().Address() != c.creator {
		panic("arisancircle: only the organizer can start the circle")
	}
	if c.status != StatusOpen {
		panic("arisancircle: circle already started or closed")
	}
	if len(c.members) < minMembers {
		panic("arisancircle: need at least 2 members to start")
	}
	c.startHeight = runtime.ChainHeight()
	h := uint64(1469598103934665603)
	h = fnv1a(h, c.name)
	h = fnv1a(h, strconv.Itoa(c.id))
	h = fnv1a(h, strconv.FormatInt(c.startHeight, 10))
	for _, m := range c.members {
		h = fnv1a(h, string(m))
	}
	c.seed = xorshift64(h)
	c.status = StatusActive
	c.round = 1
	c.paid = make([]bool, len(c.members))
}

// Contribute pays the caller's share for the current round. Attach exactly
// the circle's contribution with -send, e.g. -send 1000000ugnot for 1 GNOT.
func Contribute(cur realm, id int) {
	mustCurrent(cur)
	if !cur.Previous().IsUserCall() {
		panic("arisancircle: contribute must be called directly by a user (maketx call)")
	}
	c := getCircle(id)
	if c.status != StatusActive {
		panic("arisancircle: circle is not active")
	}
	caller := cur.Previous().Address()
	idx := c.memberIndex(caller)
	if idx < 0 {
		panic("arisancircle: only members can contribute")
	}
	if c.paid[idx] {
		panic("arisancircle: already contributed this round")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(Denom) != c.contribution {
		panic("arisancircle: attach exactly " + strconv.FormatInt(c.contribution, 10) + "ugnot with -send")
	}
	c.paid[idx] = true
}

// DrawWinner draws and pays the current round's winner once every member
// has contributed. Anyone may call it; the winner is fixed by the seed,
// so the caller cannot influence the outcome. Returns the winner address.
func DrawWinner(cur realm, id int) address {
	mustCurrent(cur)
	rejectCoins()
	c := getCircle(id)
	if c.status != StatusActive {
		panic("arisancircle: circle is not active")
	}
	if c.paidCount() != len(c.members) {
		panic("arisancircle: round not fully contributed yet (" +
			strconv.Itoa(c.paidCount()) + "/" + strconv.Itoa(len(c.members)) + " paid)")
	}
	winner := c.drawWinner()
	pot := c.pot()
	// Record before paying so state is consistent even if inspected mid-call.
	c.winners = append(c.winners, winner)
	c.payouts = append(c.payouts, pot)
	sendUgnot(cur, winner, pot)
	if len(c.winners) == len(c.members) {
		c.status = StatusFinished
	} else {
		c.round++
		c.paid = make([]bool, len(c.members))
	}
	return winner
}

// CancelCircle cancels a circle. Organizer only. Before start no funds are
// held. While active, contributions paid into the current incomplete round
// are refunded to their payers; completed rounds' payouts stand. A round
// that is fully paid cannot be cancelled — draw it instead.
func CancelCircle(cur realm, id int) {
	mustCurrent(cur)
	rejectCoins()
	c := getCircle(id)
	if cur.Previous().Address() != c.creator {
		panic("arisancircle: only the organizer can cancel the circle")
	}
	if c.status == StatusFinished || c.status == StatusCancelled {
		panic("arisancircle: circle already closed")
	}
	if c.status == StatusActive {
		if c.paidCount() == len(c.members) {
			panic("arisancircle: round is fully paid; call DrawWinner instead of cancelling")
		}
		// Refund current-round contributions.
		for i, m := range c.members {
			if c.paid[i] {
				c.paid[i] = false
				sendUgnot(cur, m, c.contribution)
			}
		}
	}
	c.status = StatusCancelled
}

// ---------- read-only getters ----------

// CircleCount returns how many circles have ever been created.
func CircleCount() int { return len(circles) }

// RealmBalance returns the ugnot currently held by this realm (pots in
// progress). It should always equal the sum of contributions paid into
// incomplete rounds.
func RealmBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(RealmPath), Denom)
}

// CircleName returns the circle's name.
func CircleName(id int) string { return getCircle(id).name }

// CircleCreator returns the organizer address.
func CircleCreator(id int) address { return getCircle(id).creator }

// CircleContribution returns the per-member per-round contribution in ugnot.
func CircleContribution(id int) int64 { return getCircle(id).contribution }

// CircleStatus returns 0=open, 1=active, 2=finished, 3=cancelled.
func CircleStatus(id int) int { return getCircle(id).status }

// CircleRound returns the current round (0 before start).
func CircleRound(id int) int { return getCircle(id).round }

// MemberCount returns the current number of members.
func MemberCount(id int) int { return len(getCircle(id).members) }

// MemberAt returns the member address at index i (join order).
func MemberAt(id int, i int) address {
	c := getCircle(id)
	if i < 0 || i >= len(c.members) {
		panic("arisancircle: member index out of range")
	}
	return c.members[i]
}

// IsMember reports whether addr belongs to the circle.
func IsMember(id int, addr address) bool {
	return getCircle(id).memberIndex(addr) >= 0
}

// HasPaid reports whether addr has contributed for the current round.
func HasPaid(id int, addr address) bool {
	c := getCircle(id)
	idx := c.memberIndex(addr)
	if idx < 0 || c.status != StatusActive {
		return false
	}
	return c.paid[idx]
}

// PaidCount returns how many members have paid the current round.
func PaidCount(id int) int {
	c := getCircle(id)
	if c.status != StatusActive {
		return 0
	}
	return c.paidCount()
}

// PotUgnot returns the full pot paid to each round's winner.
func PotUgnot(id int) int64 { return getCircle(id).pot() }

// WinnerCount returns how many rounds have been drawn.
func WinnerCount(id int) int { return len(getCircle(id).winners) }

// WinnerOf returns the winner of a completed round (1-indexed).
func WinnerOf(id int, round int) address {
	c := getCircle(id)
	if round < 1 || round > len(c.winners) {
		panic("arisancircle: round not drawn yet")
	}
	return c.winners[round-1]
}

// PayoutOf returns the pot paid in a completed round (1-indexed), in ugnot.
func PayoutOf(id int, round int) int64 {
	c := getCircle(id)
	if round < 1 || round > len(c.payouts) {
		panic("arisancircle: round not drawn yet")
	}
	return c.payouts[round-1]
}

// statusLabel renders a status for humans.
func statusLabel(status int) string {
	switch status {
	case StatusOpen:
		return "open (joining)"
	case StatusActive:
		return "active"
	case StatusFinished:
		return "finished"
	case StatusCancelled:
		return "cancelled"
	}
	return "unknown"
}

// formatGnot renders ugnot as a GNOT decimal string, e.g. 1500000 -> "1.5".
func formatGnot(ugnot int64) string {
	whole := ugnot / ugnotPerGnot
	frac := ugnot % ugnotPerGnot
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fs := strconv.FormatInt(frac+ugnotPerGnot, 10)[1:] // zero-pad to 6
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs
}
