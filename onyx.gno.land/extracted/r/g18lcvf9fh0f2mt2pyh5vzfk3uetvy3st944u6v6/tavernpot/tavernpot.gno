// Package tavernpot implements "Tavern Pot": a rotating savings circle
// (arisan) on Gno.land.
//
// A group of 2-12 people agrees on a fixed contribution per round. Every
// round each active member contributes the same amount into a shared pot,
// and one member — in the fixed join order — takes the whole pot. The
// circle ends once every active member has taken the pot once, and then
// each member gets their security deposit back.
//
// The anti-runaway rules are enforced by the realm, not by trust:
//   - every member locks a security deposit when joining;
//   - a member who misses the round deadline can be penalized by ANYONE:
//     their deposit is seized to cover the missing contribution, so the
//     round can still complete and the recipient still gets a full pot
//     (one contribution per settled member, contributed or penalized);
//   - a member whose remaining deposit drops below one contribution is
//     expelled: they lose their future turn (and the pot they would have
//     received) but keep paying nothing more. Their seized deposit stays
//     in the pot; if the expulsion ends the circle, the round's fresh
//     contributions are refunded to the members who paid them;
//   - a member can top up their deposit to stay in the circle.
//
// All money movement uses the OriginSend pattern from the official
// atomicswap example: payments are only accepted from a direct user call
// (maketx call), so a malicious intermediate realm cannot fake a payment
// with a "phantom" send envelope.
package tavernpot

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Denomination of the native testnet coin.
const denom = "ugnot"

// Circle statuses.
const (
	statusForming   = "forming"
	statusActive    = "active"
	statusFinished  = "finished"
	statusCancelled = "cancelled"
)

// Limits chosen so a circle stays small, legible and cheap to run.
const (
	minMembers      = 2
	maxMembersCap   = 12
	minContribution = 1000          // ugnot; avoids dust circles
	maxContribution = 1000000000000 // ugnot (1,000,000 GNOT); keeps pot math far from int64 overflow
	minRoundLength  = 10            // blocks
	maxRoundLength  = 100000        // blocks (~6 days at ~5s/block)
	maxNameLen      = 64
)

// Circle is one rotating savings circle.
type Circle struct {
	ID                   int
	Name                 string
	Creator              address
	Contribution         int64 // ugnot each member pays per round
	Deposit              int64 // security deposit each member locks at join
	RoundLength          int64 // blocks per round
	MaxMembers           int
	Status               string
	Members              []address // join order == payout order
	Deposits             []int64   // remaining deposit, parallel to Members
	Defaults             []int     // default count, parallel to Members
	Received             []bool    // has taken the pot, parallel to Members
	PaidThisRound        []bool    // settled (contributed or penalized) this round
	ContributedThisRound []bool    // paid a fresh contribution this round (vs penalized), parallel to Members
	Active               []bool    // false once expelled
	CurrentRound         int       // 1-based
	RoundStart           int64     // block height the current round started at
	PotsPaid             int
	TotalPaidOut         int64
}

var (
	circles      []*Circle
	nextCircleID = 1
)

// ---------------------------------------------------------------------------
// Public entry points (crossing functions; first arg is the realm handle)
// ---------------------------------------------------------------------------

// CreateCircle creates a new circle and makes the caller its first member.
// The caller must attach exactly `deposit` ugnot with the call.
// The circle becomes active automatically once MaxMembers have joined.
func CreateCircle(cur realm, name string, contribution, deposit, roundLength int64, maxMembers int) int {
	mustUserCall(cur)
	if len(name) == 0 || len(name) > maxNameLen {
		panic("name must be 1-64 characters")
	}
	if contribution < minContribution {
		panic("contribution too small")
	}
	if contribution > maxContribution {
		panic("contribution too large")
	}
	for i := 0; i < len(name); i++ {
		if name[i] < 0x20 || name[i] == 0x7f {
			panic("name must be printable characters")
		}
	}
	if deposit < contribution {
		panic("deposit must be at least one contribution")
	}
	if roundLength < minRoundLength || roundLength > maxRoundLength {
		panic("round length out of range")
	}
	if maxMembers < minMembers || maxMembers > maxMembersCap {
		panic("circle size must be 2-12 members")
	}
	sent := mustExactSend(deposit)
	_ = sent

	creator := cur.Previous().Address()
	c := &Circle{
		ID:                   nextCircleID,
		Name:                 name,
		Creator:              creator,
		Contribution:         contribution,
		Deposit:              deposit,
		RoundLength:          roundLength,
		MaxMembers:           maxMembers,
		Status:               statusForming,
		Members:              []address{creator},
		Deposits:             []int64{deposit},
		Defaults:             []int{0},
		Received:             []bool{false},
		PaidThisRound:        []bool{false},
		ContributedThisRound: []bool{false},
		Active:               []bool{true},
		CurrentRound:         0,
		RoundStart:           0,
	}
	nextCircleID++
	circles = append(circles, c)
	return c.ID
}

// JoinCircle joins an existing forming circle, locking `Deposit` ugnot.
// When the last seat is taken the circle activates and round 1 starts.
func JoinCircle(cur realm, id int) {
	mustUserCall(cur)
	c := mustGetCircle(id)
	if c.Status != statusForming {
		panic("circle is not forming")
	}
	caller := cur.Previous().Address()
	if memberIndex(c, caller) >= 0 {
		panic("already a member")
	}
	if len(c.Members) >= c.MaxMembers {
		panic("circle is full")
	}
	mustExactSend(c.Deposit)
	c.Members = append(c.Members, caller)
	c.Deposits = append(c.Deposits, c.Deposit)
	c.Defaults = append(c.Defaults, 0)
	c.Received = append(c.Received, false)
	c.PaidThisRound = append(c.PaidThisRound, false)
	c.ContributedThisRound = append(c.ContributedThisRound, false)
	c.Active = append(c.Active, true)
	if len(c.Members) == c.MaxMembers {
		c.Status = statusActive
		c.CurrentRound = 1
		c.RoundStart = runtime.ChainHeight()
	}
}

// LeaveCircle leaves a forming circle and refunds the caller's deposit.
// The creator cannot leave; they must cancel the circle instead.
func LeaveCircle(cur realm, id int) {
	mustUserCall(cur)
	c := mustGetCircle(id)
	if c.Status != statusForming {
		panic("circle is not forming")
	}
	caller := cur.Previous().Address()
	if caller == c.Creator {
		panic("creator must cancel the circle instead")
	}
	i := memberIndex(c, caller)
	if i < 0 {
		panic("not a member")
	}
	refund := c.Deposits[i]
	c.Members = append(c.Members[:i], c.Members[i+1:]...)
	c.Deposits = append(c.Deposits[:i], c.Deposits[i+1:]...)
	c.Defaults = append(c.Defaults[:i], c.Defaults[i+1:]...)
	c.Received = append(c.Received[:i], c.Received[i+1:]...)
	c.PaidThisRound = append(c.PaidThisRound[:i], c.PaidThisRound[i+1:]...)
	c.ContributedThisRound = append(c.ContributedThisRound[:i], c.ContributedThisRound[i+1:]...)
	c.Active = append(c.Active[:i], c.Active[i+1:]...)
	if refund > 0 {
		payCoins(cur, caller, refund)
	}
}

// CancelCircle cancels a forming circle (creator only) and refunds every
// member's deposit.
func CancelCircle(cur realm, id int) {
	mustUserCall(cur)
	c := mustGetCircle(id)
	if c.Status != statusForming {
		panic("circle is not forming")
	}
	if cur.Previous().Address() != c.Creator {
		panic("only the creator can cancel")
	}
	for i, m := range c.Members {
		if c.Deposits[i] > 0 {
			amount := c.Deposits[i]
			c.Deposits[i] = 0
			payCoins(cur, m, amount)
		}
	}
	c.Status = statusCancelled
}

// Contribute pays this round's contribution. Every active member must
// contribute every round — including the member who takes the pot.
func Contribute(cur realm, id int) {
	mustUserCall(cur)
	c := mustGetCircle(id)
	if c.Status != statusActive {
		panic("circle is not active")
	}
	caller := cur.Previous().Address()
	i := memberIndex(c, caller)
	if i < 0 || !c.Active[i] {
		panic("not an active member")
	}
	if c.PaidThisRound[i] {
		panic("already contributed this round")
	}
	mustExactSend(c.Contribution)
	c.PaidThisRound[i] = true
	c.ContributedThisRound[i] = true
}

// ClaimPot pays the whole pot of the current round to its recipient: the
// first active member (in join order) who has not taken the pot yet.
// The pot is one contribution per settled member, so shares of members
// penalized this round are covered by their seized deposits.
// Requires every active member to have settled this round, either by
// contributing or by being penalized.
func ClaimPot(cur realm, id int) {
	mustUserCall(cur)
	c := mustGetCircle(id)
	if c.Status != statusActive {
		panic("circle is not active")
	}
	recipient, ok := currentRecipient(c)
	if !ok {
		panic("no recipient left")
	}
	if cur.Previous().Address() != recipient {
		panic("only the round recipient can claim the pot")
	}
	if !allSettled(c) {
		panic("round is not fully settled yet")
	}
	pot := claimablePot(c)
	i := memberIndex(c, recipient)
	c.TotalPaidOut += pot
	c.PotsPaid++
	c.Received[i] = true
	if allReceived(c) {
		c.Status = statusFinished
	} else {
		c.CurrentRound++
		c.RoundStart = runtime.ChainHeight()
		for j := range c.PaidThisRound {
			c.PaidThisRound[j] = false
			c.ContributedThisRound[j] = false
		}
	}
	payCoins(cur, recipient, pot)
}

// Penalize seizes the deposit of a member who missed the round deadline.
// Anyone may call it. The seized deposit (up to one contribution) covers
// the missing contribution, so the round can complete and the recipient
// still gets a full pot. A member whose remaining deposit falls below one
// contribution is expelled. If the expulsion ends the circle, the round's
// fresh contributions are refunded to the members who paid them.
func Penalize(cur realm, id int, member address) {
	mustUserCall(cur)
	c := mustGetCircle(id)
	if c.Status != statusActive {
		panic("circle is not active")
	}
	if runtime.ChainHeight() < c.RoundStart+c.RoundLength {
		panic("round deadline has not passed yet")
	}
	i := memberIndex(c, member)
	if i < 0 || !c.Active[i] {
		panic("not an active member")
	}
	if c.PaidThisRound[i] {
		panic("member already settled this round")
	}
	seize := c.Contribution
	if c.Deposits[i] < seize {
		seize = c.Deposits[i]
	}
	c.Deposits[i] -= seize
	c.Defaults[i]++
	c.PaidThisRound[i] = true
	if c.Deposits[i] < c.Contribution {
		c.Active[i] = false
	}
	if activeCount(c) == 0 || allReceived(c) {
		// No recipient is left to take this round's pot: return the fresh
		// contributions of this round to the members who paid them. Seized
		// deposits stay in the realm (forfeited by the defaulters).
		c.Status = statusFinished
		for j := range c.Members {
			if c.ContributedThisRound[j] {
				c.ContributedThisRound[j] = false
				payCoins(cur, c.Members[j], c.Contribution)
			}
		}
	}
}

// TopUpDeposit adds ugnot to the caller's remaining deposit, e.g. to
// recover from a default and stay in the circle.
func TopUpDeposit(cur realm, id int) {
	mustUserCall(cur)
	c := mustGetCircle(id)
	if c.Status != statusForming && c.Status != statusActive {
		panic("circle is closed")
	}
	caller := cur.Previous().Address()
	i := memberIndex(c, caller)
	if i < 0 || !c.Active[i] {
		panic("not an active member")
	}
	sent := unsafe.OriginSend()
	amount := sent.AmountOf(denom)
	if amount <= 0 {
		panic("must send ugnot to top up")
	}
	requireSingleDenom(sent)
	c.Deposits[i] += amount
}

// WithdrawDeposit returns the caller's remaining deposit. Allowed once the
// circle is finished or cancelled, or immediately after being expelled.
func WithdrawDeposit(cur realm, id int) {
	mustUserCall(cur)
	c := mustGetCircle(id)
	caller := cur.Previous().Address()
	i := memberIndex(c, caller)
	if i < 0 {
		panic("not a member")
	}
	if c.Status != statusFinished && c.Status != statusCancelled && c.Active[i] {
		panic("deposit is locked until the circle finishes")
	}
	amount := c.Deposits[i]
	if amount <= 0 {
		panic("nothing to withdraw")
	}
	c.Deposits[i] = 0
	payCoins(cur, caller, amount)
}

// ---------------------------------------------------------------------------
// Read helpers
// ---------------------------------------------------------------------------

// CircleCount returns the number of circles ever created.
func CircleCount() int {
	return len(circles)
}

// GetCircle returns a COPY of the circle with the given id, or nil.
// Callers must never get a handle to the stored state (official Gno
// review guide #3: no exported pointers to mutable state).
func GetCircle(id int) *Circle {
	c := getCircle(id)
	if c == nil {
		return nil
	}
	return c.copy()
}

// getCircle returns the stored circle. Internal use only: the returned
// pointer aliases realm state and must never leak to callers.
func getCircle(id int) *Circle {
	for _, c := range circles {
		if c.ID == id {
			return c
		}
	}
	return nil
}

// copy deep-copies the circle (all parallel slices are cloned, so
// mutating the copy cannot touch stored state).
func (c *Circle) copy() *Circle {
	cp := *c
	cp.Members = append([]address(nil), c.Members...)
	cp.Deposits = append([]int64(nil), c.Deposits...)
	cp.Defaults = append([]int(nil), c.Defaults...)
	cp.Received = append([]bool(nil), c.Received...)
	cp.PaidThisRound = append([]bool(nil), c.PaidThisRound...)
	cp.ContributedThisRound = append([]bool(nil), c.ContributedThisRound...)
	cp.Active = append([]bool(nil), c.Active...)
	return &cp
}

// PotAmount returns the nominal pot of the current round (active members
// x contribution), or 0 if the circle is not active. The pot actually paid
// by ClaimPot can be larger: it also includes shares covered by seized
// deposits of members penalized this round (see claimablePot).
func PotAmount(id int) int64 {
	c := mustGetCircle(id)
	if c.Status != statusActive {
		return 0
	}
	return int64(activeCount(c)) * c.Contribution
}

// RoundDeadline returns the block height at which the current round ends,
// or 0 if the circle is not active. Other realms and off-chain readers can
// use it (with BlocksRemaining) without parsing Render output.
func RoundDeadline(id int) int64 {
	c := mustGetCircle(id)
	if c.Status != statusActive {
		return 0
	}
	return c.RoundStart + c.RoundLength
}

// BlocksRemaining returns how many blocks are left in the current round
// (0 once the deadline has passed, or when the circle is not active).
func BlocksRemaining(id int) int64 {
	c := mustGetCircle(id)
	if c.Status != statusActive {
		return 0
	}
	left := c.RoundStart + c.RoundLength - runtime.ChainHeight()
	if left < 0 {
		return 0
	}
	return left
}

// CurrentRecipient returns the address that takes the pot this round.
func CurrentRecipient(id int) (address, bool) {
	c := mustGetCircle(id)
	return currentRecipient(c)
}

// RealmAddress returns this realm's own address (handy for funding checks).
func RealmAddress(cur realm) address {
	return cur.Address()
}

// ---------------------------------------------------------------------------
// Render: the gnoweb UI
// ---------------------------------------------------------------------------

// Render returns a Markdown page for gnoweb. "" lists all circles,
// "/<id>" (or "<id>") shows one circle in detail.
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "" {
		return renderHome()
	}
	id, err := strconv.Atoi(path)
	if err != nil {
		return "# Tavern Pot\n\nUnknown page: `" + escapeInline(path) + "`\n"
	}
	c := GetCircle(id)
	if c == nil {
		return "# Tavern Pot\n\nNo circle with id " + path + ".\n"
	}
	return renderCircle(c)
}

// escapeInline escapes user-supplied text before it is written into
// Markdown output (official Gno review guide #10): without it a circle
// name can inject links or break table cells.
func escapeInline(s string) string {
	r := strings.NewReplacer(
		"\\", "\\\\",
		"|", "\\|",
		"[", "\\[",
		"]", "\\]",
		"`", "\\`",
		"<", "&lt;",
		">", "&gt;",
		"\n", " ",
		"\r", " ",
	)
	return r.Replace(s)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🍺 Tavern Pot — Rotating Savings Circles (Arisan)\n\n")
	b.WriteString("A group contributes a fixed amount every round; each round one member — in join order — takes the whole pot. Miss a deadline and your security deposit is seized to cover your share; miss too often and you are expelled and lose your turn.\n\n")
	b.WriteString("**How to play (via `gnokey maketx call`):** `CreateCircle` → others `JoinCircle` → each round `Contribute` → recipient `ClaimPot` → if someone is late, anyone may `Penalize` them after the deadline → when everyone has taken the pot once, each member `WithdrawDeposit`s their deposit back.\n\n")
	if len(circles) == 0 {
		b.WriteString("_No circles yet — be the first to start one!_\n")
		return b.String()
	}
	b.WriteString("| ID | Name | Contribution | Members | Round | Pot | Pots paid | Status |\n|---:|---|---|---:|---:|---:|---:|---|\n")
	for _, c := range circles {
		b.WriteString("| " + strconv.Itoa(c.ID) + " | [" + escapeInline(c.Name) + "](" + webPrefix() + ":" + strconv.Itoa(c.ID) + ") | " + strconv.FormatInt(c.Contribution, 10) + " ugnot | " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) + " | ")
		if c.Status == statusActive {
			b.WriteString(strconv.Itoa(c.CurrentRound))
		} else {
			b.WriteString("—")
		}
		b.WriteString(" | ")
		if c.Status == statusActive {
			b.WriteString(strconv.FormatInt(PotAmount(c.ID), 10) + " ugnot")
		} else {
			b.WriteString("—")
		}
		b.WriteString(" | " + strconv.Itoa(c.PotsPaid) + " | " + c.Status + " |\n")
	}
	return b.String()
}

func renderCircle(c *Circle) string {
	var b strings.Builder
	b.WriteString("# 🍺 " + escapeInline(c.Name) + "\n\n")
	b.WriteString("- **Status:** " + c.Status + "\n")
	b.WriteString("- **Contribution:** " + strconv.FormatInt(c.Contribution, 10) + " ugnot / round\n")
	b.WriteString("- **Security deposit:** " + strconv.FormatInt(c.Deposit, 10) + " ugnot\n")
	b.WriteString("- **Round length:** " + strconv.FormatInt(c.RoundLength, 10) + " blocks\n")
	b.WriteString("- **Pot this round:** " + strconv.FormatInt(PotAmount(c.ID), 10) + " ugnot\n")
	if claimablePot(c) > PotAmount(c.ID) {
		b.WriteString("- **Covered by seized deposits:** " + strconv.FormatInt(claimablePot(c)-PotAmount(c.ID), 10) + " ugnot — the recipient's pot is " + strconv.FormatInt(claimablePot(c), 10) + " ugnot\n")
	}
	b.WriteString("- **Pots paid so far:** " + strconv.Itoa(c.PotsPaid) + " (total " + strconv.FormatInt(c.TotalPaidOut, 10) + " ugnot)\n")
	if c.Status == statusActive {
		recipient, _ := currentRecipient(c)
		b.WriteString("- **Current round:** " + strconv.Itoa(c.CurrentRound) + " (started at height " + strconv.FormatInt(c.RoundStart, 10) + ", deadline at height " + strconv.FormatInt(c.RoundStart+c.RoundLength, 10) + ")\n")
		b.WriteString("- **Deadline:** " + strconv.FormatInt(BlocksRemaining(c.ID), 10) + " blocks left — after that, anyone may `Penalize` members who have not contributed\n")
		b.WriteString("- **Next to take the pot:** `" + recipient.String() + "`\n")
	}
	b.WriteString("\n## Members (payout order)\n\n")
	b.WriteString("| # | Member | Deposit left | Defaults | Took pot | Paid this round | Active |\n|---:|---|---:|---:|---:|---:|---|\n")
	for i, m := range c.Members {
		b.WriteString("| " + strconv.Itoa(i+1) + " | `" + m.String() + "` | " + strconv.FormatInt(c.Deposits[i], 10) + " | " + strconv.Itoa(c.Defaults[i]) + " | " + boolStr(c.Received[i]) + " | " + boolStr(c.PaidThisRound[i]) + " | " + boolStr(c.Active[i]) + " |\n")
	}
	b.WriteString("\n[← Back to all circles](" + webPrefix() + ") \n")
	return b.String()
}

// webPrefix returns this realm's gnoweb URL prefix, e.g.
// "/r/g1abc.../tavernpot", so Render can build absolute detail links
// that keep working no matter which address deploys the realm.
func webPrefix() string {
	r := unsafe.CurrentRealm()
	return "/r/" + r.Address().String() + "/tavernpot"
}

func boolStr(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}

// ---------------------------------------------------------------------------
// Internals
// ---------------------------------------------------------------------------

func mustGetCircle(id int) *Circle {
	c := getCircle(id)
	if c == nil {
		panic("unknown circle id")
	}
	return c
}

func memberIndex(c *Circle, a address) int {
	for i, m := range c.Members {
		if m == a {
			return i
		}
	}
	return -1
}

// settledCount is the number of members who settled the current round,
// either by contributing or by having their deposit seized.
func settledCount(c *Circle) int {
	n := 0
	for _, settled := range c.PaidThisRound {
		if settled {
			n++
		}
	}
	return n
}

// claimablePot is the pot the current recipient takes: one contribution
// per settled member. A penalized member's seized deposit covers their
// share, so the pot stays full even when someone defaults.
func claimablePot(c *Circle) int64 {
	return int64(settledCount(c)) * c.Contribution
}

func activeCount(c *Circle) int {
	n := 0
	for _, a := range c.Active {
		if a {
			n++
		}
	}
	return n
}

// currentRecipient is the first active member (join order) who has not
// taken the pot yet.
func currentRecipient(c *Circle) (address, bool) {
	for i, m := range c.Members {
		if c.Active[i] && !c.Received[i] {
			return m, true
		}
	}
	return address(""), false
}

func allSettled(c *Circle) bool {
	for i := range c.Members {
		if c.Active[i] && !c.PaidThisRound[i] {
			return false
		}
	}
	return true
}

func allReceived(c *Circle) bool {
	for i := range c.Members {
		if c.Active[i] && !c.Received[i] {
			return false
		}
	}
	return true
}

// mustUserCall enforces the direct-user-call rule: payments and state
// changes are only accepted from a real EOA call, never from another
// realm or a `maketx run` script (phantom-payment protection).
func mustUserCall(cur realm) {
	if !cur.IsCurrent() {
		panic("not the current realm")
	}
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls accepted")
	}
}

// mustExactSend requires the call to attach exactly `amount` ugnot and
// nothing else.
func mustExactSend(amount int64) chain.Coins {
	sent := unsafe.OriginSend()
	if sent.AmountOf(denom) != amount {
		panic("must send exactly " + strconv.FormatInt(amount, 10) + " ugnot")
	}
	requireSingleDenom(sent)
	return sent
}

func requireSingleDenom(sent chain.Coins) {
	if len(sent) != 1 || sent[0].Denom != denom {
		panic("only ugnot is accepted")
	}
}

// payCoins sends `amount` ugnot from this realm to `to`.
func payCoins(cur realm, to address, amount int64) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	coins := chain.Coins{{Denom: denom, Amount: amount}}
	banker_.SendCoins(cur.Address(), to, coins)
}
