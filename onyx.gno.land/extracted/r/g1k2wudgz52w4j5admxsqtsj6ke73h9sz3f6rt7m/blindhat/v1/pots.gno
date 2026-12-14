package blindhat

import (
	"chain"
	"chain/banker"
	"time"
)

// pay sends amount from the gas pot while it covers it, and says whether it did.
func (r *round) pay(cur realm, to address, amount int64) bool {
	if amount <= 0 || r.GasPot < amount {
		return false
	}
	r.GasPot -= amount
	send(cur, to, amount)
	return true
}

func send(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: ugnot, Amount: amount}})
}

// end is when the host may take back what is left: two weeks after reveal
// night (the Detective prize window), or exchange day with no reveal night.
func (r *round) end() int64 {
	if r.RevealAt == 0 {
		return r.ExchangeAt
	}
	return r.RevealAt + prizeAfter + prizeWindow
}

// Refund returns what is left in both pots to the host, once the round has
// ended or been cancelled.
func Refund(cur realm, id uint64) {
	r := mustRound(id)
	r.mustHost(cur)
	if !r.Cancelled && time.Now().Unix() < r.end() {
		panic("The round has not ended yet.")
	}
	amount := r.GasPot + r.DetectivePot
	if amount == 0 {
		panic("Nothing is left to refund.")
	}
	r.GasPot, r.DetectivePot, r.Refunded = 0, 0, true
	send(cur, r.Host, amount)
	chain.Emit("Refund", "id", idStr(id))
}

// ClaimPrize pays a Detective their share. The first claim, from a week after
// reveal night, fixes the winners from the reveals made so far.
func ClaimPrize(cur realm, id uint64) {
	r := mustRound(id)
	defer r.save()
	r.mustLive()
	now := time.Now().Unix()
	if r.RevealAt == 0 || now < r.RevealAt+prizeAfter || now >= r.end() {
		panic("Prizes can be claimed from a week after reveal night, for a week.")
	}
	if !r.prizeFixed {
		r.prizeFixed = true
		for _, m := range r.active() {
			if r.detective(m) {
				r.winners = append(r.winners, m.Addr)
			}
		}
		if len(r.winners) > 0 {
			r.share = r.DetectivePot / int64(len(r.winners))
		}
	}
	who := cur.Previous().Address()
	m := r.member(who)
	won := false
	for _, w := range r.winners {
		won = won || w == who
	}
	if !won || r.share == 0 {
		panic("You have no prize in this round.")
	}
	if m.Claimed {
		panic("You have claimed your prize.")
	}
	m.Claimed = true
	r.DetectivePot -= r.share
	send(cur, who, r.share)
	chain.Emit("ClaimPrize", "id", idStr(id), "who", who.String())
}
