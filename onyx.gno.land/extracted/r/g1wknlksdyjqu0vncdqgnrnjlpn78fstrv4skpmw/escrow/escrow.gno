package escrow

// Escrow — a milestone escrow where the release rule is a state machine over
// block heights, and every transition is refused if the state does not allow it.
//
// Three choices decide whether an escrow protects anybody:
//
//   * the deadline is fixed at funding time. An escrow whose deadline can be
//     extended by the party who owes the money is not a deadline.
//   * a release needs the payer's approval before the deadline and no approval
//     after it. If late approval also works, the payer can approve at leisure and
//     the deadline protects nobody; if approval is not needed late, the deadline
//     is a confiscation.
//   * the state is derived from the stored transitions, not from a single
//     "status" field that every new branch forgets to update. `State` answers from
//     the facts; a stored field is a cache of them.
//
// Each of those has a test that fails when the choice is reversed, and each was
// injected as a defect to prove the test fails.

import (
	"chain/runtime"
	"strconv"
)

// States an escrow can be in.
const (
	Open_     = "open"       // funded, before the deadline, not approved
	Approved_ = "approved"   // funded, before the deadline, payer approved
	Released_ = "released"   // paid out
	Refunded_ = "refunded"   // paid back to the payer
	Expired_  = "expired"    // deadline passed, nobody acted
)

// Deal is one escrow.
type Deal struct {
	ID       int64
	Payer    string
	Payee    string
	Amount   int64
	Deadline int64 // block height
	Funded   bool
	OK       bool // payer approved
	Paid     bool // released to the payee
	Back     bool // refunded to the payer
}

var deals []Deal

func mustD(id int64) int {
	for i := 0; i < len(deals); i++ {
		if deals[i].ID == id {
			return i
		}
	}
	panic("escrow: no such deal: " + strconv.FormatInt(id, 10))
}

// Open creates a deal. The deadline is fixed here and never moves.
func Open(cur realm, payee string, amount int64, deadline int64) int64 {
	who := cur.Previous().Address().String()
	if payee == "" {
		panic("escrow: empty payee")
	}
	if payee == who {
		panic("escrow: payer and payee are the same party")
	}
	if amount <= 0 {
		panic("escrow: amount must be positive")
	}
	if deadline <= runtime.ChainHeight() {
		panic("escrow: deadline must be in the future")
	}
	id := int64(len(deals) + 1)
	deals = append(deals, Deal{ID: id, Payer: who, Payee: payee, Amount: amount,
		Deadline: deadline})
	return id
}

// Fund marks the deal funded. Only the payer can fund, and only once.
func Fund(cur realm, id int64) {
	i := mustD(id)
	if cur.Previous().Address().String() != deals[i].Payer {
		panic("escrow: only the payer funds")
	}
	if deals[i].Funded {
		panic("escrow: already funded")
	}
	if deals[i].Paid || deals[i].Back {
		panic("escrow: already settled")
	}
	deals[i].Funded = true
}

// Approve is the payer saying "the work is done". It is only meaningful before
// the deadline: after it, the payee's route is Release on the strength of the
// deadline alone, and a late approval would let the payer choose the moment.
func Approve(cur realm, id int64) {
	i := mustD(id)
	if cur.Previous().Address().String() != deals[i].Payer {
		panic("escrow: only the payer approves")
	}
	if !deals[i].Funded {
		panic("escrow: not funded")
	}
	if runtime.ChainHeight() >= deals[i].Deadline {
		panic("escrow: the approval window has closed")
	}
	if deals[i].OK {
		panic("escrow: already approved")
	}
	deals[i].OK = true
}

// Release pays the payee: needed before the deadline, not needed after it.
func Release(cur realm, id int64) {
	i := mustD(id)
	if !deals[i].Funded {
		panic("escrow: not funded")
	}
	if deals[i].Paid || deals[i].Back {
		panic("escrow: already settled")
	}
	if runtime.ChainHeight() < deals[i].Deadline && !deals[i].OK {
		panic("escrow: the payer has not approved and the deadline has not passed")
	}
	deals[i].Paid = true
}

// Refund returns the money to the payer. It is only available after the
// deadline: before it, the payee still has time to deliver.
func Refund(cur realm, id int64) {
	i := mustD(id)
	if !deals[i].Funded {
		panic("escrow: not funded")
	}
	if deals[i].Paid || deals[i].Back {
		panic("escrow: already settled")
	}
	if runtime.ChainHeight() < deals[i].Deadline {
		panic("escrow: the deadline has not passed")
	}
	deals[i].Back = true
}

// ---- reads: derived from the facts, never from a status column --------------

func State(id int64) string {
	i := mustD(id)
	d := deals[i]
	if d.Paid {
		return Released_
	}
	if d.Back {
		return Refunded_
	}
	if !d.Funded {
		return "unfunded"
	}
	if runtime.ChainHeight() >= d.Deadline && !d.OK {
		return Expired_
	}
	if d.OK {
		return Approved_
	}
	return Open_
}

func Count() int { return len(deals) }

func AmountOf(id int64) int64 { return deals[mustD(id)].Amount }

func DeadlineOf(id int64) int64 { return deals[mustD(id)].Deadline }

func PayerOf(id int64) string { return deals[mustD(id)].Payer }

func PayeeOf(id int64) string { return deals[mustD(id)].Payee }

// Settled is the number of deals that have reached a terminal state. It is a
// read over the rows, so a deal cannot be settled twice without being counted
// twice.
func Settled() int {
	n := 0
	for i := 0; i < len(deals); i++ {
		if deals[i].Paid || deals[i].Back {
			n++
		}
	}
	return n
}

// Render is the markdown view gnoweb shows.
func Render(path string) string {
	s := "# Escrow\n\nA milestone escrow: the deadline is fixed at open, approval only works\nbefore it, and the state is derived from the stored facts.\n\n"
	if len(deals) == 0 {
		return s + "No deals yet.\n"
	}
	s += "| id | payer | payee | amount | deadline | state |\n|---|---|---|---|---|---|\n"
	for i := 0; i < len(deals); i++ {
		d := deals[i]
		s += "| " + strconv.FormatInt(d.ID, 10) + " | " + d.Payer + " | " + d.Payee + " | " +
			strconv.FormatInt(d.Amount, 10) + " | " + strconv.FormatInt(d.Deadline, 10) + " | " +
			State(d.ID) + " |\n"
	}
	return s
}
