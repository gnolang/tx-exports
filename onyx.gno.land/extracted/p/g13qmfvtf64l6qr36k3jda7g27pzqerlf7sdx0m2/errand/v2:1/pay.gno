package errand

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

// Denom is the coin priced skills are paid in.
const Denom = "ugnot"

// Payment states.
const (
	PayHeld     = "held"     // in the task's escrow address
	PayPaid     = "paid"     // sent to the worker that completed the task
	PayRefunded = "refunded" // sent back to the requester
)

// Payment is the coins a requester sent with a task of a priced skill.
//
// Submit moves them out of the realm's balance into an address of their
// own, the realm's sub-address "task/<id>", so anyone can check on chain
// that every open task's coins are still there. When the task ends they go
// to the worker if it completed, and back to the requester otherwise.
type Payment struct {
	Amount int64   // in ugnot; 0 for a free skill
	Escrow address // the task's sub-address while the coins are held
	Status string  // PayHeld, PayPaid or PayRefunded; "" for a free skill
	To     address // who received the coins
	Height int64   // block where they were released
}

// The methods below are the Inbox's public API. A realm calls them from
// its crossing functions with its own realm value, inbox.Claim(0, cur, id):
// the caller is cur.Previous(), and coins move with cur's banker.

// Submit validates input against the skill and stores a new task in the
// submitted state. For a priced skill the requester must call the realm
// directly (gnokey maketx call, or an A2A bridge doing the same) and send
// exactly the price in ugnot; the coins stay in the task's escrow address
// until the task ends. A free skill accepts no coins.
func (in *Inbox) Submit(_ int, rlm realm, skill, input, ref string) Task {
	sk := in.card.skill(skill)
	if sk == nil {
		panic("errand: unknown skill " + strconv.Quote(skill))
	}
	sent := unsafe.OriginSend()
	if sk.Price == 0 {
		if len(sent) > 0 {
			panic("errand: skill " + sk.ID + " is free; send no coins")
		}
		return in.submit(rlm.Previous().Address(), skill, input, ref)
	}
	if !rlm.Previous().IsUserCall() {
		panic("errand: skill " + sk.ID + " is priced; call the realm directly from an account")
	}
	price := chain.Coins{{Denom, sk.Price}}
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount != sk.Price {
		panic("errand: skill " + sk.ID + " costs " + price.String() + "; sent " + sent.String())
	}
	c := in.submit(rlm.Previous().Address(), skill, input, ref)
	t := in.task(c.ID)
	escrow := rlm.Sub(escrowPath(t.ID))
	banker.NewBanker(banker.BankerTypeRealmSend, rlm).SendCoins(rlm.Address(), escrow.Address(), price)
	t.Pay = Payment{Amount: sk.Price, Escrow: escrow.Address(), Status: PayHeld}
	emitPay(t)
	return t.copy()
}

// Claim moves a submitted async task to working and assigns it to the
// calling worker.
func (in *Inbox) Claim(_ int, rlm realm, id string) Task {
	return in.claim(rlm.Previous().Address(), id)
}

// Reject refuses a submitted async task without working on it, and refunds
// a held payment.
func (in *Inbox) Reject(_ int, rlm realm, id, reason string) Task {
	in.reject(rlm.Previous().Address(), id, reason)
	return in.release(0, rlm, id)
}

// Ask pauses a task the calling worker holds and asks the requester a
// question.
func (in *Inbox) Ask(_ int, rlm realm, id, question string) Task {
	return in.ask(rlm.Previous().Address(), id, question)
}

// Answer lets the requester reply to a question; the task goes back to the
// worker that holds it.
func (in *Inbox) Answer(_ int, rlm realm, id, reply string) Task {
	return in.answer(rlm.Previous().Address(), id, reply)
}

// Complete finishes a task the calling worker holds, with a result, and
// pays the worker a held payment.
func (in *Inbox) Complete(_ int, rlm realm, id, result string) Task {
	in.complete(rlm.Previous().Address(), id, result)
	return in.release(0, rlm, id)
}

// Fail ends a task the calling worker holds without a result, and refunds
// a held payment.
func (in *Inbox) Fail(_ int, rlm realm, id, reason string) Task {
	in.fail(rlm.Previous().Address(), id, reason)
	return in.release(0, rlm, id)
}

// Cancel lets the requester withdraw a task that has not ended, and
// refunds a held payment.
func (in *Inbox) Cancel(_ int, rlm realm, id string) Task {
	in.cancel(rlm.Previous().Address(), id)
	return in.release(0, rlm, id)
}

// Settle completes a sync task in the transaction that submitted it.
func (in *Inbox) Settle(_ int, rlm realm, id, result string) Task {
	return in.settle(rlm.Address(), id, result)
}

// SettleFailed ends a sync task as failed in the transaction that submitted
// it, keeping the reason on chain.
func (in *Inbox) SettleFailed(_ int, rlm realm, id, reason string) Task {
	return in.settleFailed(rlm.Address(), id, reason)
}

// release sends the coins of an ended task out of its escrow address: to
// the worker if the task completed, back to the requester otherwise.
func (in *Inbox) release(_ int, rlm realm, id string) Task {
	t := in.mustTask(id)
	if t.Pay.Status != PayHeld || !t.State.Terminal() {
		return t.copy()
	}
	to, status := t.Requester, PayRefunded
	if t.State == StateCompleted {
		to, status = t.Worker, PayPaid
	}
	escrow := rlm.Sub(escrowPath(t.ID))
	banker.NewBanker(banker.BankerTypeRealmSend, escrow).
		SendCoins(escrow.Address(), to, chain.Coins{{Denom, t.Pay.Amount}})
	t.Pay.Status = status
	t.Pay.To = to
	t.Pay.Height = runtime.ChainHeight()
	emitPay(t)
	return t.copy()
}

// escrowPath is the sub-realm path that holds a task's coins.
func escrowPath(id string) string { return "task/" + id }

func emitPay(t *Task) {
	chain.Emit("ErrandPayment",
		"id", t.ID,
		"status", t.Pay.Status,
		"amount", strconv.FormatInt(t.Pay.Amount, 10)+Denom,
		"to", t.Pay.To.String(),
	)
}
