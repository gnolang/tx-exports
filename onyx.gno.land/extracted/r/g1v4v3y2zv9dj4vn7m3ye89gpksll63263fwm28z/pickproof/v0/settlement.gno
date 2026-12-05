package pickproof

import (
	"chain"
	"chain/banker"
	"strconv"
)

// Settlement rules (fixed for every round):
//
//   - Completed round: every entrant gets their deposit back, except entrants
//     whose offer expired. Forfeited deposits are split equally between
//     claimed winners; the integer remainder goes to the first claimed winner.
//     If nobody claimed, forfeits are refunded too.
//   - Cancelled round: every entrant gets their full deposit back.
//   - Each entrant withdraws their own payout, once. There is no mass payout.

func complete(r *Round, now int64) {
	transition(r, StateCompleted)
	r.FinishedAt = now
	if r.ForfeitPot > 0 {
		if r.Claimed > 0 {
			r.BonusShare = r.ForfeitPot / int64(r.Claimed)
			r.BonusDust = r.ForfeitPot % int64(r.Claimed)
		} else {
			r.refundAll = true
		}
	}
	chain.Emit("Completed", "id", r.ID, "claimed", strconv.Itoa(r.Claimed))
}

func settled(r *Round) bool {
	return r.State == StateCompleted || r.State == StateCancelled
}

// Withdraw pays the caller what a finished round owes them.
func Withdraw(cur realm, id string) {
	r := mustGet(id)
	if !settled(r) {
		panic("round is not finished")
	}
	caller := cur.Previous().Address()
	if r.withdrawn.Has(caller.String()) {
		panic("already withdrawn")
	}
	amount := Owed(id, caller)
	if amount == 0 {
		panic("nothing to withdraw")
	}
	r.withdrawn.Set(caller.String(), true) // state first, then send
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), caller, chain.Coins{chain.NewCoin(denom, amount)})
	chain.Emit("Withdrawn", "id", id, "to", caller.String(), "amount", strconv.FormatInt(amount, 10))
}

// Owed returns what addr can withdraw from a finished round: 0 if the round
// is not finished, addr did not enter, or addr already withdrew.
func Owed(id string, addr address) int64 {
	r := mustGet(id)
	if !settled(r) || !r.entered.Has(addr.String()) || r.withdrawn.Has(addr.String()) {
		return 0
	}
	if r.State == StateCancelled {
		return r.Deposit
	}
	p := position(r, addr)
	st := SlotWaitlist
	if p >= 0 && p < len(r.SlotState) {
		st = r.SlotState[p]
	}
	var amount int64
	if st != SlotExpired || r.refundAll {
		amount += r.Deposit
	}
	if st == SlotClaimed {
		amount += r.BonusShare
		if p == firstClaimed(r) {
			amount += r.BonusDust
		}
	}
	return amount
}

// HasWithdrawn reports whether addr already withdrew from round id.
func HasWithdrawn(id string, addr address) bool {
	return mustGet(id).withdrawn.Has(addr.String())
}

func firstClaimed(r *Round) int {
	for p, st := range r.SlotState {
		if st == SlotClaimed {
			return p
		}
	}
	return -1
}
