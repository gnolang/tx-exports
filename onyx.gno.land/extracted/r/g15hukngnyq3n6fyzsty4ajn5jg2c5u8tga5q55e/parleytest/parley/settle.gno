package parley

import (
	"chain"
)

// Fund locks the payment for a matched request. Only the payer can call it,
// and the call must carry exactly the winning amount.
//
// The payer is the owner on a Paying request and the winning filler on a
// Receiving one.
//
// On a swap where the owner locked the token when posting, this call is the
// whole settlement: the payment goes to the owner and the tokens to the
// winner in this one step, and both deposits come back.
func Fund(cur realm, id uint64) {
	enter()
	caller := cur.Previous()
	r := mustRequest(id)
	t := now()

	if r.status != StatusMatched {
		panic("request is not waiting for payment")
	}
	if caller.Address() != r.payer() {
		panic("only the payer can fund")
	}
	if t >= r.fundEnd {
		panic("the funding window is over")
	}
	takeExact(caller.IsUserCall(), r.amount)
	if r.tokensLocked() {
		payer, owner := caller.Address(), r.owner
		credit(owner, r.amount)
		n := r.tokensHeld
		r.tokensHeld = 0
		tokenCredit(payer, r.token, n)
		returnDeposits(r)
		addCompleted(payer)
		addCompleted(owner)
		r.status = StatusSettled
		chain.Emit("RequestSettled", "id", utoa(id), "how", "swapped")
		return
	}
	r.payment = r.amount
	r.confirmEnd = t + r.step
	r.status = StatusFunded
	chain.Emit("RequestFunded", "id", utoa(id), "amount", itoa(r.amount))
}

// Deliver settles a swap in which the winner brings the token. Only the
// winner can call it, once the owner has locked the payment.
//
// The winner must first approve this realm's address for the token amount.
// This call then takes the tokens, credits them to the owner, credits the
// payment to the winner and returns both deposits, all in one step. If the
// tokens cannot be taken in full, nothing happens.
//
// The approval and this call are meant to go in one transaction, with any
// call that gets the tokens put before them: if any of them fails, none of
// them happened.
func Deliver(cur realm, id uint64) {
	enter()
	refuseCoins()
	r := mustRequest(id)
	if !r.byDelivery() {
		panic("this request does not settle by delivery")
	}
	if r.status != StatusFunded {
		panic("no payment is locked")
	}
	winner := r.offers[r.winner].filler
	if cur.Previous().Address() != winner {
		panic("only the winner can deliver")
	}
	pullTokens(0, cur, r.token, winner, r.tokenAmount)
	tokenCredit(r.owner, r.token, r.tokenAmount)
	payOut(r, winner)
	addCompleted(r.owner)
	addCompleted(winner)
	r.status = StatusSettled
	chain.Emit("RequestSettled", "id", utoa(id), "how", "delivered")
}

// Default ends a deal whose next step was not taken in time. Anyone can
// call it once that step's window is over.
//
//   - The payer did not lock the payment: the payer's deposit goes to the
//     payee, and the payee's own deposit comes back. Tokens the owner
//     locked when posting go back to the owner.
//   - On a swap settled by delivery, the winner did not deliver: the
//     payment goes back to the owner with the owner's deposit, and the
//     winner's deposit goes to the owner.
func Default(cur realm, id uint64) {
	enter()
	refuseCoins()
	r := mustRequest(id)
	switch {
	case r.status == StatusMatched:
		if now() < r.fundEnd {
			panic("the payer still has time to fund")
		}
		w := r.offers[r.winner]
		total := r.ownerDeposit + w.deposit
		r.ownerDeposit = 0
		w.deposit = 0
		credit(r.payee(), total)
		returnTokens(r)
	case r.status == StatusFunded && r.byDelivery():
		if now() < r.confirmEnd {
			panic("the winner still has time to deliver")
		}
		w := r.offers[r.winner]
		total := r.payment + r.ownerDeposit + w.deposit
		r.payment = 0
		r.ownerDeposit = 0
		w.deposit = 0
		credit(r.owner, total)
	default:
		panic("request is not waiting for payment")
	}
	r.status = StatusDefaulted
	chain.Emit("RequestDefaulted", "id", utoa(id))
}

// returnDeposits gives the owner and the winner their deposits back.
func returnDeposits(r *request) {
	w := r.offers[r.winner]
	od, wd := r.ownerDeposit, w.deposit
	r.ownerDeposit = 0
	w.deposit = 0
	credit(r.owner, od)
	credit(w.filler, wd)
}

func payOut(r *request, to address) {
	p := r.payment
	r.payment = 0
	credit(to, p)
	returnDeposits(r)
}

// Release pays the payee. Only the payer can call it. A swap settled by
// delivery cannot be released: the payment moves only when the token does.
func Release(cur realm, id uint64) {
	enter()
	refuseCoins()
	r := mustRequest(id)
	if r.status != StatusFunded {
		panic("no payment is locked")
	}
	if r.byDelivery() {
		panic("this request settles by delivery")
	}
	if cur.Previous().Address() != r.payer() {
		panic("only the payer can release")
	}
	payee, payer := r.payee(), r.payer()
	payOut(r, payee)
	addCompleted(payer)
	addCompleted(payee)
	r.status = StatusSettled
	chain.Emit("RequestSettled", "id", utoa(id), "how", "released")
}

// Claim pays the payee when the payer has neither released nor been
// refunded by the confirm deadline. Only the payee can call it. A swap
// settled by delivery cannot be claimed: the winner is paid by delivering.
func Claim(cur realm, id uint64) {
	enter()
	refuseCoins()
	r := mustRequest(id)
	if r.status != StatusFunded {
		panic("no payment is locked")
	}
	if r.byDelivery() {
		panic("this request settles by delivery")
	}
	if cur.Previous().Address() != r.payee() {
		panic("only the payee can claim")
	}
	if now() < r.confirmEnd {
		panic("the payer still has time to release")
	}
	payee, payer := r.payee(), r.payer()
	payOut(r, payee)
	addCompleted(payer)
	addCompleted(payee)
	r.status = StatusSettled
	chain.Emit("RequestSettled", "id", utoa(id), "how", "claimed")
}

// Refund sends the locked payment back to the payer. Only the payee can
// call it.
func Refund(cur realm, id uint64) {
	enter()
	refuseCoins()
	r := mustRequest(id)
	if r.status != StatusFunded {
		panic("no payment is locked")
	}
	if cur.Previous().Address() != r.payee() {
		panic("only the payee can refund")
	}
	payOut(r, r.payer())
	r.status = StatusRefunded
	chain.Emit("RequestRefunded", "id", utoa(id))
}
