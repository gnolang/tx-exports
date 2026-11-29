// Package arisan implements a rotating savings circle (arisan) on Gno.land.
//
// A circle has up to 10 members. Every member pays a fixed contribution
// (iuran) per round and deposits a security deposit up front. In each round,
// one member receives the whole pot, in order of the payout slots assigned
// at join time. The pot is NOT handed out at once: the recipient gets 40%
// up front and the remaining 60% in one-contribution tranches, one per
// following round, only if that round's contribution is paid. This is what
// makes fleeing unprofitable: a member who stops paying after receiving
// forfeits the deposit and the unreleased tranches, and the math in the spec
// shows the net result is always negative (see arisan-math-spec-2026-11-29.md).
//
// Money rules, enforced by the code:
//   - Every state-changing entry point is a crossing function (its first
//     parameter is `cur realm`), so it can only be called by a direct user
//     transaction. Code realms calling them panic.
//   - Every payment is verified against the exact amount declared in the
//     transaction (unsafe.OriginSend). Wrong amounts panic.
//   - A member who misses one round loses the payout slot; a member who
//     misses two rounds in a row is expelled and forfeits the deposit plus
//     any unreleased pot. Forfeited money stays in the realm and funds the
//     reserve that keeps the remaining members whole.
//   - The realm never distributes an accounting "reserve" number. Finish
//     distributes the realm's ACTUAL remaining coin balance, measured with
//     banker.GetCoin, so a payout can never exceed what is really there.
//
// All amounts are in ugnot (1 GNOT = 1,000,000 ugnot). The demo circle uses
// a 10 GNOT contribution, a 12 GNOT deposit, 5 members and a 10-block round
// window, but any circle is created with its own parameters.
package arisan

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Member statuses.
const statusActive = 0
const statusExited = 1
const statusExpelled = 2

// Circle states.
const stateOpen = 0
const stateActive = 1
const stateFinished = 2

// Member is one participant in a circle.
type Member struct {
	Addr            address
	PayoutRound     int
	PaidMask        int
	PaidCount       int
	Received        int64
	Missed          int
	Status          int
	DepositReturned bool
}

// Circle is one savings circle.
type Circle struct {
	ID          int
	Creator     address
	Contribution int64
	Deposit     int64
	Window      int64
	MaxMembers  int
	Pot         int64
	StartHeight int64
	State       int
	Members     []*Member
	SettledUpTo int
	FreeSlots   []int
}

var circles []*Circle
var nextCircleID int

// ---- internal helpers ----

func mustCircle(id int) *Circle {
	for _, c := range circles {
		if c.ID == id {
			return c
		}
	}
	panic("unknown circle")
}

func findMember(c *Circle, addr address) *Member {
	for _, m := range c.Members {
		if m.Addr == addr {
			return m
		}
	}
	return nil
}

func hasPaid(m *Member, r int) bool {
	if r < 1 {
		return false
	}
	return m.PaidMask&(1<<(r-1)) != 0
}

func paidAll(m *Member, r int) bool {
	for k := 1; k <= r; k++ {
		if !hasPaid(m, k) {
			return false
		}
	}
	return true
}

// finalRound is the last round of the circle: the highest payout round still
// held by an active member. It shrinks when members exit or are expelled.
func finalRound(c *Circle) int {
	fr := 0
	for _, m := range c.Members {
		if m.Status == statusActive && m.PayoutRound > fr {
			fr = m.PayoutRound
		}
	}
	return fr
}

// roundAt returns the round open at block height h (0 if not started yet).
func roundAt(c *Circle, h int64) int {
	if c.StartHeight == 0 || h < c.StartHeight {
		return 0
	}
	return int((h-c.StartHeight)/c.Window) + 1
}

// settleableUpTo returns the highest round whose window has closed, capped
// at the final round.
func settleableUpTo(c *Circle) int {
	if c.StartHeight == 0 {
		return 0
	}
	r := roundAt(c, runtime.ChainHeight()) - 1
	fr := finalRound(c)
	if r > fr {
		r = fr
	}
	if r < 0 {
		r = 0
	}
	return r
}

// requireUserCall rejects calls that do not come from a direct user
// transaction. A code realm (maketx run) calling through is refused, so a
// smart contract cannot pay or join on someone's behalf.
func requireUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call accepted")
	}
}

// requirePayment checks that the transaction carries exactly amount ugnot.
func requirePayment(cur realm, amount int64) {
	sent := unsafe.OriginSend()
	if sent.AmountOf("ugnot") != amount {
		panic("wrong payment amount")
	}
}

// payOut sends amount ugnot from the realm's own balance to the address.
func payOut(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

// ---- circle lifecycle ----

// CreateCircle creates a new savings circle with the given parameters and
// returns its id. Contribution and deposit are in ugnot, window is the
// round length in blocks. The pot is fixed at creation as
// maxMembers * contribution.
func CreateCircle(cur realm, contribution int64, deposit int64, window int64, maxMembers int) int {
	requireUserCall(cur)
	if contribution <= 0 {
		panic("contribution must be positive")
	}
	if deposit < 0 {
		panic("deposit must not be negative")
	}
	if window < 1 {
		panic("window must be at least 1 block")
	}
	if maxMembers < 2 || maxMembers > 10 {
		panic("circle size must be between 2 and 10")
	}
	nextCircleID++
	c := &Circle{
		ID:           nextCircleID,
		Creator:      cur.Previous().Address(),
		Contribution: contribution,
		Deposit:      deposit,
		Window:       window,
		MaxMembers:   maxMembers,
		Pot:          int64(maxMembers) * contribution,
		State:        stateOpen,
	}
	circles = append(circles, c)
	return c.ID
}

// Join joins a circle. Before the circle starts, the caller pays the deposit
// and takes the next payout slot (slot 1 goes to the first member, and so
// on). After the start, the caller may take a freed future slot as a
// replacement member, paying the deposit plus catch-up contributions for the
// rounds that already elapsed.
func Join(cur realm, circleID int) {
	requireUserCall(cur)
	c := mustCircle(circleID)
	caller := cur.Previous().Address()
	if findMember(c, caller) != nil {
		panic("already a member")
	}
	if c.State == stateOpen {
		if len(c.Members) >= c.MaxMembers {
			panic("circle is full")
		}
		requirePayment(cur, c.Deposit)
		m := &Member{
			Addr:        caller,
			PayoutRound: len(c.Members) + 1,
			Status:      statusActive,
		}
		c.Members = append(c.Members, m)
		return
	}
	if c.State != stateActive {
		panic("circle is finished")
	}
	// Replacement: take the earliest freed slot whose round is still ahead.
	nowRound := roundAt(c, runtime.ChainHeight())
	slot := -1
	slotIdx := -1
	for i, s := range c.FreeSlots {
		if s > nowRound {
			slot = s
			slotIdx = i
			break
		}
	}
	if slot < 0 {
		panic("no free slot to replace")
	}
	catchUp := c.Contribution * int64(nowRound-1)
	requirePayment(cur, c.Deposit+catchUp)
	m := &Member{
		Addr:        caller,
		PayoutRound: slot,
		Status:      statusActive,
	}
	for r := 1; r < nowRound; r++ {
		m.PaidMask |= 1 << (r - 1)
		m.PaidCount++
	}
	c.Members = append(c.Members, m)
	c.FreeSlots = append(c.FreeSlots[:slotIdx], c.FreeSlots[slotIdx+1:]...)
}

// Start starts a full circle. Only the creator can start, and only once the
// circle is full. Round 1 opens at the current block height.
func Start(cur realm, circleID int) {
	requireUserCall(cur)
	c := mustCircle(circleID)
	if c.Creator != cur.Previous().Address() {
		panic("only the creator can start the circle")
	}
	if c.State != stateOpen {
		panic("circle already started")
	}
	if len(c.Members) != c.MaxMembers {
		panic("circle is not full yet")
	}
	c.StartHeight = runtime.ChainHeight()
	c.State = stateActive
}

// Contribute pays the contribution for the currently open round. The
// payment must be exactly one round's contribution, sent with the call.
// A round can only be paid while its window is open.
func Contribute(cur realm, circleID int) {
	requireUserCall(cur)
	c := mustCircle(circleID)
	if c.State != stateActive {
		panic("circle is not active")
	}
	m := findMember(c, cur.Previous().Address())
	if m == nil {
		panic("not a member")
	}
	if m.Status != statusActive {
		panic("member is not active")
	}
	r := roundAt(c, runtime.ChainHeight())
	if r < 1 || r > finalRound(c) {
		panic("no open round to contribute to")
	}
	if hasPaid(m, r) {
		panic("round already paid")
	}
	requirePayment(cur, c.Contribution)
	m.PaidMask |= 1 << (r - 1)
	m.PaidCount++
}

// ---- settlement ----

// Settle closes every round whose window has ended and releases the payouts
// for those rounds. Anyone can call it; it never moves the caller's money.
func Settle(cur realm, circleID int) {
	c := mustCircle(circleID)
	if c.State != stateActive {
		panic("circle is not active")
	}
	settleUpTo(cur, c, settleableUpTo(c))
}

func settleUpTo(cur realm, c *Circle, upTo int) {
	for k := c.SettledUpTo + 1; k <= upTo; k++ {
		settleRound(cur, c, k)
	}
}

func settleRound(cur realm, c *Circle, k int) {
	// 1. Record misses for round k.
	for _, m := range c.Members {
		if m.Status != statusActive {
			continue
		}
		if hasPaid(m, k) {
			m.Missed = 0
			continue
		}
		m.Missed++
		if m.Missed >= 2 {
			expelMember(c, m)
		} else if m.PayoutRound > 0 && m.Received == 0 {
			// Lost the payout slot for missing a round before receiving.
			if m.PayoutRound > k {
				c.FreeSlots = append(c.FreeSlots, m.PayoutRound)
			}
			m.PayoutRound = 0
		}
		// Members who already received only have their next tranche held.
	}
	// 2. Release tranches for round k: the round-k recipient gets the
	// first tranche, and every earlier recipient gets the follow-up
	// tranche for this round, provided they paid every round so far.
	for _, m := range c.Members {
		if m.Status != statusActive {
			continue
		}
		if m.PayoutRound == 0 || m.PayoutRound > k {
			continue
		}
		if m.Received >= c.Pot {
			continue
		}
		if paidAll(m, k) {
			releaseTranche(cur, c, m, k)
		}
	}
	c.SettledUpTo = k
}

// releaseTranche pays the tranche a member is owed for round k:
// two contributions at the payout round (40% of the pot), one contribution
// per following round, and everything remaining at the final round.
func releaseTranche(cur realm, c *Circle, m *Member, k int) {
	if m.Received >= c.Pot {
		return
	}
	var amount int64
	if k >= finalRound(c) {
		amount = c.Pot - m.Received
	} else if k == m.PayoutRound {
		amount = 2 * c.Contribution
	} else {
		amount = c.Contribution
		if amount > c.Pot-m.Received {
			amount = c.Pot - m.Received
		}
	}
	if amount <= 0 {
		return
	}
	payOut(cur, m.Addr, amount)
	m.Received += amount
}

// expelMember removes a member after two consecutive missed rounds. The
// deposit and any unreleased pot stay in the realm: they fund the reserve
// that keeps the remaining members whole.
func expelMember(c *Circle, m *Member) {
	m.Status = statusExpelled
	if m.PayoutRound > 0 && m.PayoutRound > roundAt(c, runtime.ChainHeight()) {
		c.FreeSlots = append(c.FreeSlots, m.PayoutRound)
	}
	m.PayoutRound = 0
}

// Exit leaves the circle voluntarily. The deposit is forfeited and the
// contributions already paid stay in the pool; if the member had a future
// payout slot, it is freed for a replacement.
func Exit(cur realm, circleID int) {
	requireUserCall(cur)
	c := mustCircle(circleID)
	if c.State != stateActive {
		panic("circle is not active")
	}
	m := findMember(c, cur.Previous().Address())
	if m == nil {
		panic("not a member")
	}
	if m.Status != statusActive {
		panic("member is not active")
	}
	if m.PayoutRound > 0 && m.PayoutRound > roundAt(c, runtime.ChainHeight()) {
		c.FreeSlots = append(c.FreeSlots, m.PayoutRound)
	}
	m.PayoutRound = 0
	m.Status = statusExited
}

// Finish closes a circle after its last round settled: it returns the
// deposit to every member who paid every round, and shares whatever is
// actually left in the realm (forfeited deposits and unreleased pots, net
// of the shortfalls they covered) equally among those members. If nobody
// qualifies, the remainder goes to the creator.
func Finish(cur realm, circleID int) {
	c := mustCircle(circleID)
	if c.State != stateActive {
		panic("circle is not active")
	}
	fr := finalRound(c)
	if settleableUpTo(c) < fr {
		panic("circle is not complete yet")
	}
	settleUpTo(cur, c, fr)
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	good := []*Member{}
	for _, m := range c.Members {
		if m.Status == statusActive && paidAll(m, fr) {
			good = append(good, m)
		}
	}
	for _, m := range good {
		bk.SendCoins(cur.Address(), m.Addr, chain.Coins{{Denom: "ugnot", Amount: c.Deposit}})
		m.DepositReturned = true
	}
	// Share the ACTUAL remaining balance, never an accounting number.
	remain := bk.GetCoin(cur.Address(), "ugnot")
	if remain > 0 {
		if len(good) > 0 {
			share := remain / int64(len(good))
			for _, m := range good {
				if share > 0 {
					bk.SendCoins(cur.Address(), m.Addr, chain.Coins{{Denom: "ugnot", Amount: share}})
				}
			}
		} else {
			bk.SendCoins(cur.Address(), c.Creator, chain.Coins{{Denom: "ugnot", Amount: remain}})
		}
	}
	c.State = stateFinished
}

// ---- read-only views ----

// CircleCount returns the number of circles created so far.
func CircleCount() int {
	return len(circles)
}

// CurrentRound returns the round open at the current block height, or 0 if
// the circle has not started.
func CurrentRound(circleID int) int {
	c := mustCircle(circleID)
	return roundAt(c, runtime.ChainHeight())
}

// FinalRound returns the last round of the circle (the highest payout round
// still held by an active member).
func FinalRound(circleID int) int {
	return finalRound(mustCircle(circleID))
}

func stateName(s int) string {
	if s == stateOpen {
		return "open"
	}
	if s == stateActive {
		return "active"
	}
	return "finished"
}

func statusName(s int) string {
	if s == statusActive {
		return "active"
	}
	if s == statusExited {
		return "exited"
	}
	return "expelled"
}

// CircleInfo returns a one-line summary of a circle.
func CircleInfo(circleID int) string {
	c := mustCircle(circleID)
	return "circle " + strconv.Itoa(c.ID) + " " + stateName(c.State) +
		" members " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) +
		" contribution " + strconv.FormatInt(c.Contribution, 10) +
		" deposit " + strconv.FormatInt(c.Deposit, 10) +
		" pot " + strconv.FormatInt(c.Pot, 10) +
		" round " + strconv.Itoa(roundAt(c, runtime.ChainHeight())) +
		" final " + strconv.Itoa(finalRound(c)) +
		" settled " + strconv.Itoa(c.SettledUpTo)
}

// MemberInfo returns a one-line summary of one member.
func MemberInfo(circleID int, addr address) string {
	c := mustCircle(circleID)
	m := findMember(c, addr)
	if m == nil {
		return "not a member"
	}
	return addr.String() + " " + statusName(m.Status) +
		" payout " + strconv.Itoa(m.PayoutRound) +
		" paid " + strconv.Itoa(m.PaidCount) +
		" received " + strconv.FormatInt(m.Received, 10) +
		" missed " + strconv.Itoa(m.Missed) +
		" deposit returned " + strconv.FormatBool(m.DepositReturned)
}

// Render renders the list of circles, or one circle's detail when the path
// is a circle id.
func Render(path string) string {
	id, err := strconv.Atoi(strings.TrimPrefix(path, "/"))
	if err == nil {
		c := mustCircle(id)
		s := "# Arisan circle " + strconv.Itoa(c.ID) + "\n\n"
		s += CircleInfo(c.ID) + "\n\n"
		for _, m := range c.Members {
			s += MemberInfo(c.ID, m.Addr) + "\n"
		}
		return s
	}
	s := "# Arisan\n\nRotating savings circles on-chain. Every member pays a fixed contribution per round and one member per round receives the pot, released in stages so fleeing never pays.\n\n"
	if len(circles) == 0 {
		s += "No circles yet. Create one with CreateCircle.\n"
		return s
	}
	for _, c := range circles {
		s += CircleInfo(c.ID) + "\n"
	}
	return s
}
