// Package tavernescrow is a milestone escrow realm: a payer locks ugnot
// for a piece of work, the payee marks it done, and the payer releases
// the funds. Either party can raise a dispute, which a neutral arbiter
// settles by splitting the funds between payer and payee. If the payee
// never marks the work done before the deadline, anyone can trigger a
// refund back to the payer.
//
// State machine:
//
//	Open --MarkDone(payee)--> Done --Release(payer)--> Released
//	  |                         |
//	  +--Release(payer)---------+
//	  |                         |
//	  +--Dispute(payer|payee)---+--> Disputed --Resolve(arbiter)--> Resolved
//	  |
//	  +--RefundTimeout(anyone, after deadline)--> Refunded
//
// Released, Resolved and Refunded are terminal: no further mutation.
//
// Security notes (following the Gno security patterns):
//   - Caller identity always comes from cur.Previous().Address(), never
//     from OriginCaller, so an intermediary realm cannot impersonate a
//     party. Every mutating entry point first checks cur.IsCurrent().
//   - CreateEscrow only accepts a direct user call (IsUserCall), because
//     unsafe.OriginSend() only describes a real receipt at this realm
//     when the caller is a pure EOA; an intermediate realm could attach
//     -send to the tx and spend the envelope elsewhere, leaving a
//     phantom payment behind.
//   - All validation failures panic. In Gno, returning an error does
//     NOT revert state, so every check runs before any mutation and
//     failures abort the transaction instead.
//   - Payouts always go to the recorded payer/payee addresses, whoever
//     triggers them, so a third party can never redirect funds.
package tavernescrow

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

// Status is the lifecycle state of an escrow.
type Status int

const (
	StatusOpen Status = iota
	StatusDone
	StatusReleased
	StatusDisputed
	StatusResolved
	StatusRefunded
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusDone:
		return "done"
	case StatusReleased:
		return "released"
	case StatusDisputed:
		return "disputed"
	case StatusResolved:
		return "resolved"
	case StatusRefunded:
		return "refunded"
	default:
		return "unknown"
	}
}

const (
	// denom is the only coin this realm escrows. Keeping it to the
	// native coin avoids fake-denom and allowance complexity.
	denom = "ugnot"
	// maxTitleLen bounds the user-supplied title stored on-chain.
	maxTitleLen = 140
	// maxDeadlineSeconds caps how far out a deadline may be set (1 year).
	maxDeadlineSeconds = 365 * 24 * 60 * 60
)

// Escrow is one locked milestone payment. Fields are unexported; other
// realms read state through EscrowInfo so they cannot mutate it.
type Escrow struct {
	payer    address
	payee    address
	arbiter  address
	amount   int64 // ugnot
	title    string
	deadline time.Time
	status   Status
	// payeePercent records the arbiter split once resolved (0-100);
	// 100 for a plain Release, 0 for a timeout refund.
	payeePercent int
}

var escrows []*Escrow

// CreateEscrow locks the ugnot sent with this call (-send) for payee,
// arbitrated by arbiter if the parties disagree. The caller is the
// payer. deadlineSeconds is how long the payee has to mark the work
// done before the payer can reclaim the funds via RefundTimeout.
// Returns the escrow id (1-based).
func CreateEscrow(cur realm, payee, arbiter address, title string, deadlineSeconds int64) int {
	assertLive(cur)
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	payer := cur.Previous().Address()

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("send exactly one positive ugnot coin with -send")
	}
	amount := sent[0].Amount

	if !payee.IsValid() {
		panic("invalid payee address")
	}
	if !arbiter.IsValid() {
		panic("invalid arbiter address")
	}
	if payee == payer {
		panic("payee must differ from payer")
	}
	if arbiter == payer || arbiter == payee {
		panic("arbiter must be neutral (differ from payer and payee)")
	}
	if title == "" {
		panic("title must not be empty")
	}
	if len(title) > maxTitleLen {
		panic("title too long (max 140 chars)")
	}
	if deadlineSeconds <= 0 {
		panic("deadline must be in the future")
	}
	if deadlineSeconds > maxDeadlineSeconds {
		panic("deadline too far out (max 1 year)")
	}

	e := &Escrow{
		payer:    payer,
		payee:    payee,
		arbiter:  arbiter,
		amount:   amount,
		title:    title,
		deadline: time.Now().Add(time.Duration(deadlineSeconds) * time.Second),
		status:   StatusOpen,
	}
	escrows = append(escrows, e)
	id := len(escrows)
	chain.Emit("EscrowCreated",
		"id", strconv.Itoa(id),
		"payer", payer.String(),
		"payee", payee.String(),
		"arbiter", arbiter.String(),
		"amount", strconv.FormatInt(amount, 10),
		"deadline", strconv.FormatInt(e.deadline.Unix(), 10),
	)
	return id
}

// MarkDone records that the payee finished the work. Only the payee,
// only while open, and only before the deadline: after the deadline
// the escrow belongs to the timeout-refund path. Once done, the payer
// can no longer reclaim the funds unilaterally; they must Release or
// Dispute, and the payee can Dispute if the payer stalls.
func MarkDone(cur realm, id int) {
	e := mustGet(id)
	assertCaller(cur, e.payee, "only the payee can mark done")
	if e.status != StatusOpen {
		panic("escrow is not open")
	}
	if !time.Now().Before(e.deadline) {
		panic("deadline passed; escrow can be refunded instead")
	}
	e.status = StatusDone
	chain.Emit("EscrowMarkedDone", "id", strconv.Itoa(id))
}

// Release pays the full amount to the payee. Only the payer, from open
// or done (a payer who is happy early need not wait for MarkDone).
func Release(cur realm, id int) {
	e := mustGet(id)
	assertCaller(cur, e.payer, "only the payer can release")
	if e.status != StatusOpen && e.status != StatusDone {
		panic("escrow cannot be released from status " + e.status.String())
	}
	e.status = StatusReleased
	e.payeePercent = 100
	pay(cur, e.payee, e.amount)
	chain.Emit("EscrowReleased", "id", strconv.Itoa(id),
		"payee", e.payee.String(),
		"amount", strconv.FormatInt(e.amount, 10))
}

// Dispute freezes the escrow for the arbiter. Either party may raise
// it while the escrow is open or done.
func Dispute(cur realm, id int) {
	e := mustGet(id)
	assertLive(cur)
	caller := cur.Previous().Address()
	if caller != e.payer && caller != e.payee {
		panic("only the payer or payee can dispute")
	}
	if e.status != StatusOpen && e.status != StatusDone {
		panic("escrow cannot be disputed from status " + e.status.String())
	}
	e.status = StatusDisputed
	chain.Emit("EscrowDisputed", "id", strconv.Itoa(id),
		"by", caller.String())
}

// Resolve settles a disputed escrow: payeePercent (0-100) of the amount
// goes to the payee and the rest returns to the payer. Only the arbiter.
func Resolve(cur realm, id int, payeePercent int) {
	e := mustGet(id)
	assertCaller(cur, e.arbiter, "only the arbiter can resolve")
	if e.status != StatusDisputed {
		panic("escrow is not disputed")
	}
	if payeePercent < 0 || payeePercent > 100 {
		panic("payeePercent must be between 0 and 100")
	}
	// Split without overflow: amount*pct could overflow int64 for very
	// large amounts, so divide first and add the remainder share.
	payeeAmt := (e.amount/100)*int64(payeePercent) + (e.amount%100)*int64(payeePercent)/100
	payerAmt := e.amount - payeeAmt
	e.status = StatusResolved
	e.payeePercent = payeePercent
	pay(cur, e.payee, payeeAmt)
	pay(cur, e.payer, payerAmt)
	chain.Emit("EscrowResolved", "id", strconv.Itoa(id),
		"payeePercent", strconv.Itoa(payeePercent),
		"payeeAmount", strconv.FormatInt(payeeAmt, 10),
		"payerAmount", strconv.FormatInt(payerAmt, 10))
}

// RefundTimeout returns the full amount to the payer when the payee
// never marked the work done before the deadline. Anyone may trigger
// it; the funds always go to the recorded payer. A done escrow cannot
// be refunded this way, even after the deadline.
func RefundTimeout(cur realm, id int) {
	e := mustGet(id)
	assertLive(cur)
	if e.status != StatusOpen {
		panic("only an open escrow can be refunded on timeout")
	}
	if time.Now().Before(e.deadline) {
		panic("deadline not reached yet")
	}
	e.status = StatusRefunded
	e.payeePercent = 0
	pay(cur, e.payer, e.amount)
	chain.Emit("EscrowRefunded", "id", strconv.Itoa(id),
		"payer", e.payer.String(),
		"amount", strconv.FormatInt(e.amount, 10))
}

// Count returns how many escrows have been created.
func Count() int {
	return len(escrows)
}

// EscrowInfo returns the public state of one escrow as plain values, so
// callers (including other realms) can read but never mutate it.
// deadlineUnix is seconds since the Unix epoch.
func EscrowInfo(id int) (status string, payer, payee, arbiter address, amount int64, title string, deadlineUnix int64, payeePercent int) {
	e := mustGet(id)
	return e.status.String(), e.payer, e.payee, e.arbiter, e.amount, e.title, e.deadline.Unix(), e.payeePercent
}

// pay sends amount ugnot from this realm to `to`. Zero amounts are
// skipped (a 0% or 100% resolve pays only one side).
func pay(cur realm, to address, amount int64) {
	if amount == 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: denom, Amount: amount}})
}

func mustGet(id int) *Escrow {
	if id < 1 || id > len(escrows) {
		panic("unknown escrow id")
	}
	return escrows[id-1]
}

// assertLive checks the realm token against the live call frame before
// any authority is read from it.
func assertLive(cur realm) {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
}

// assertCaller requires the immediate caller to be `want`. Callers pass
// their own cur (a non-crossing call of a crossing function), so
// Previous() still names whoever called the entry point.
func assertCaller(cur realm, want address, msg string) {
	assertLive(cur)
	if cur.Previous().Address() != want {
		panic(msg)
	}
}
