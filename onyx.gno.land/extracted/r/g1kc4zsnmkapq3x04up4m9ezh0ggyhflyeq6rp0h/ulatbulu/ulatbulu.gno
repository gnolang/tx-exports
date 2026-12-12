// Package ulatbulu implements "ulat bulu": an on-chain arisan
// (rotating savings circle, a long-standing Indonesian community
// practice) as a Gno.land realm.
//
// N members each contribute a fixed amount of ugnot every round; one
// member receives the whole pot in turn until everyone has received.
// The payout order is committed before members gather: the organizer
// locks sha256(salt) at creation, reveals the salt at start, and the
// order is derived deterministically as members sorted by
// sha256(salt || address). Nobody — organizer included — can reshuffle
// the order after seeing who joined, and anyone can recompute it.
//
// Every member locks collateral of exactly 1x the contribution when
// joining. A missed contribution is covered from that collateral, the
// late member gets a public strike, and any shortfall beyond the
// collateral is recorded as a public debt that is offset from that
// member's own future payout. Two strikes before receiving the pot
// expel the member. The realm pays the pot automatically in the same
// transaction that completes it; rounds past their block deadline can
// be closed by anyone.
//
// Custody invariant: coins held for a circle always equal
// (sum of held collateral) + (current round collections not yet paid
// out). The only ways coins leave are pot payouts, collateral refunds,
// and debt offsets. There is no admin/organizer withdraw.
package ulatbulu

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"

	"gno.land/p/nt/ufmt/v0"
)

// Circle statuses.
const (
	StatusOpen      = "Open"
	StatusActive    = "Active"
	StatusCompleted = "Completed"
	StatusCancelled = "Cancelled"
)

// Round statuses.
const (
	RoundCollecting  = "Collecting"
	RoundPaidOut     = "PaidOut"
	RoundClosedShort = "ClosedShort"
)

const (
	minCapacity = 3
	maxCapacity = 20
	denom       = "ugnot"
)

type Member struct {
	Addr       address
	Collateral int64
	Strikes    int
	Expelled   bool
	Received   bool
}

type Debt struct {
	From    address
	To      address
	Amount  int64 // remaining
	Settled bool
}

type RoundRecord struct {
	N         int
	Recipient address
	Status    string
	Collected int64
	Payout    int64
	Deadline  int64
}

type Circle struct {
	ID           int
	Name         string
	Organizer    address
	Contribution int64
	Capacity     int
	RoundBlocks  int64
	SaltHash     string
	Salt         string // revealed at Start, empty before
	Status       string
	Members      []*Member
	Order        []address // payout order, fixed at Start
	Round        int       // current round, 1-based; 0 before Start
	Deadline     int64     // block height deadline of current round
	Paid         []address // who paid in the current round
	Collected    int64     // ugnot collected for the current round
	Rounds       []RoundRecord
	Debts        []*Debt
	Ledger       []string
	TotalIn      int64 // all ugnot ever received for this circle
	TotalOut     int64 // all ugnot ever sent out for this circle
}

var (
	circles []*Circle
	nextID  int
)

// ---------- helpers ----------

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

func caller(cur realm) address {
	require(cur.Previous().IsUserCall(), "only direct user calls (maketx call) are accepted")
	return cur.Previous().Address()
}

// requireExactPayment validates the coin envelope of a payable call:
// exactly `amount` ugnot and nothing else.
func requireExactPayment(amount int64) {
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == denom && sent[0].Amount == amount,
		ufmt.Sprintf("payment must be exactly %d%s", amount, denom))
}

// requireNoPayment rejects coins attached to a non-payable call, so
// funds can never get trapped outside the custody accounting.
func requireNoPayment() {
	require(len(unsafe.OriginSend()) == 0, "this call does not accept coins")
}

func mustCircle(id int) *Circle {
	for _, c := range circles {
		if c.ID == id {
			return c
		}
	}
	panic("unknown circle id")
}

func (c *Circle) member(addr address) *Member {
	for _, m := range c.Members {
		if m.Addr == addr {
			return m
		}
	}
	return nil
}

func (c *Circle) activeMembers() []*Member {
	var out []*Member
	for _, m := range c.Members {
		if !m.Expelled {
			out = append(out, m)
		}
	}
	return out
}

func (c *Circle) log(event string) {
	c.Ledger = append(c.Ledger,
		ufmt.Sprintf("[block %d] %s", runtime.ChainHeight(), event))
}

// send pays ugnot out of the realm and accounts it against the circle.
// Callers must update state (effects) before calling send.
func (c *Circle) send(_ int, rlm realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	c.TotalOut += amount
	b := banker.NewBanker(banker.BankerTypeRealmSend, rlm)
	b.SendCoins(rlm.Address(), to, chain.Coins{{Denom: denom, Amount: amount}})
}

func sha256Hex(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, ch := range s {
		ok := (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f')
		if !ok {
			return false
		}
	}
	return true
}

// ---------- circle lifecycle ----------

// CreateCircle opens a new arisan circle. saltHash must be the hex
// sha256 of a secret salt the organizer keeps until Start; it locks
// the payout order before any member joins. Returns the circle id.
func CreateCircle(cur realm, name string, contribution int64, capacity int, roundBlocks int64, saltHash string) int {
	org := caller(cur)
	requireNoPayment()
	require(len(name) >= 1 && len(name) <= 64, "name must be 1-64 characters")
	require(contribution > 0, "contribution must be positive")
	require(capacity >= minCapacity && capacity <= maxCapacity, "capacity must be 3-20")
	require(roundBlocks > 0, "roundBlocks must be positive")
	require(isHex64(saltHash), "saltHash must be 64 lowercase hex chars (sha256)")

	nextID++
	c := &Circle{
		ID:           nextID,
		Name:         name,
		Organizer:    org,
		Contribution: contribution,
		Capacity:     capacity,
		RoundBlocks:  roundBlocks,
		SaltHash:     saltHash,
		Status:       StatusOpen,
	}
	c.log(ufmt.Sprintf("circle created by %s: contribution %d%s, capacity %d, round %d blocks, order commitment %s",
		org, contribution, denom, capacity, roundBlocks, saltHash))
	circles = append(circles, c)
	return c.ID
}

// Join takes a seat in an open circle, locking collateral of exactly
// 1x the contribution (attach it as the call's coin payment).
func Join(cur realm, circleID int) {
	addr := caller(cur)
	c := mustCircle(circleID)
	require(c.Status == StatusOpen, "circle is not open for joining")
	require(len(c.Members) < c.Capacity, "circle is full")
	require(c.member(addr) == nil, "address already joined this circle")
	requireExactPayment(c.Contribution)

	c.Members = append(c.Members, &Member{Addr: addr, Collateral: c.Contribution})
	c.TotalIn += c.Contribution
	c.log(ufmt.Sprintf("%s joined, collateral %d%s locked (%d/%d seats)",
		addr, c.Contribution, denom, len(c.Members), c.Capacity))
}

// Cancel aborts a circle that has not started yet (organizer only)
// and refunds every member's collateral in full.
func Cancel(cur realm, circleID int) {
	addr := caller(cur)
	c := mustCircle(circleID)
	requireNoPayment()
	require(addr == c.Organizer, "only the organizer can cancel")
	require(c.Status == StatusOpen, "only an open (not started) circle can be cancelled")

	c.Status = StatusCancelled
	for _, m := range c.Members {
		amt := m.Collateral
		m.Collateral = 0
		if amt > 0 {
			c.log(ufmt.Sprintf("collateral refund %d%s to %s (cancelled)", amt, denom, m.Addr))
			c.send(0, cur, m.Addr, amt)
		}
	}
	c.log("circle cancelled, all collateral refunded")
}

// Start reveals the salt, verifies it against the commitment locked
// at creation, derives the payout order deterministically, and opens
// round 1. Organizer only; needs at least 3 members.
func Start(cur realm, circleID int, salt string) {
	addr := caller(cur)
	c := mustCircle(circleID)
	requireNoPayment()
	require(addr == c.Organizer, "only the organizer can start the circle")
	require(c.Status == StatusOpen, "circle already started or finished")
	require(len(c.Members) >= minCapacity, "need at least 3 members to start")
	require(sha256Hex(salt) == c.SaltHash, "salt does not match the locked commitment")

	// Order: members sorted ascending by sha256(salt || address).
	type keyed struct {
		addr address
		key  string
	}
	ks := make([]keyed, len(c.Members))
	for i, m := range c.Members {
		ks[i] = keyed{m.Addr, sha256Hex(salt + string(m.Addr))}
	}
	for i := 0; i < len(ks); i++ {
		for j := i + 1; j < len(ks); j++ {
			if ks[j].key < ks[i].key || (ks[j].key == ks[i].key && ks[j].addr < ks[i].addr) {
				ks[i], ks[j] = ks[j], ks[i]
			}
		}
	}
	c.Order = make([]address, len(ks))
	for i, k := range ks {
		c.Order[i] = k.addr
	}
	c.Salt = salt
	c.Status = StatusActive
	c.Round = 1
	c.Deadline = runtime.ChainHeight() + c.RoundBlocks
	c.log(ufmt.Sprintf("started with %d members; salt revealed, payout order derived from commitment", len(c.Members)))
	for i, a := range c.Order {
		c.log(ufmt.Sprintf("payout order #%d: %s", i+1, a))
	}
}
