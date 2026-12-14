package breakit

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// Fund adds GNOT to an open bounty. Call it directly with gnokey maketx
// call (or a wallet) and attach the coins with -send. Calls through a
// MsgRun script or another realm are refused, because they could spend
// the attached coins before Fund sees them.
func Fund(cur realm, id uint64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("fund must be a direct user call with -send")
	}
	b := getBounty(id)
	if b.status != StatusOpen {
		panic("bounty is not open")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("send exactly one coin, in ugnot")
	}
	amt := sent[0].Amount
	if amt < MinFund {
		panic("minimum fund is 100000ugnot (0.1 GNOT)")
	}
	if b.pot > maxInt64-amt || totalHeld > maxInt64-amt {
		panic("amount too large")
	}
	key := caller.Address().String()
	c := &contribution{}
	if v := b.contributions.Get(key); v != nil {
		c = v.(*contribution)
	}
	c.amount += amt
	c.readyAt = 0 // funding again cancels any pending withdraw request
	b.contributions.Set(key, c)
	b.pot += amt
	totalHeld += amt
	chain.Emit("Funded", "id", utoa(id), "funder", key, "amount", itoa(amt), "pot", itoa(b.pot))
}

const maxInt64 = int64(9223372036854775807)

// RequestWithdraw starts the public notice period for the caller's own
// contribution. The money stays in the pot, and can still be won,
// until the notice ends and the funder calls Withdraw.
func RequestWithdraw(cur realm, id uint64) int64 {
	b := getBounty(id)
	if b.status == StatusBroken {
		panic("bounty is already broken and paid")
	}
	key := cur.Previous().Address().String()
	v := b.contributions.Get(key)
	if v == nil {
		panic("no contribution from this address")
	}
	c := v.(*contribution)
	c.readyAt = height() + b.noticeBlocks
	chain.Emit("WithdrawRequested", "id", utoa(id), "funder", key, "readyAt", itoa(c.readyAt))
	return c.readyAt
}

// CancelWithdraw clears the caller's pending withdraw request.
func CancelWithdraw(cur realm, id uint64) {
	b := getBounty(id)
	key := cur.Previous().Address().String()
	v := b.contributions.Get(key)
	if v == nil {
		panic("no contribution from this address")
	}
	v.(*contribution).readyAt = 0
	chain.Emit("WithdrawCancelled", "id", utoa(id), "funder", key)
}

// Withdraw sends the caller's own contribution back after the notice
// period. Not allowed while a break is settling.
func Withdraw(cur realm, id uint64) int64 {
	b := getBounty(id)
	if b.status != StatusOpen {
		panic("withdraw only works while the bounty is open")
	}
	to := cur.Previous().Address()
	key := to.String()
	v := b.contributions.Get(key)
	if v == nil {
		panic("no contribution from this address")
	}
	c := v.(*contribution)
	if c.readyAt == 0 {
		panic("request a withdraw first")
	}
	if height() < c.readyAt {
		panic("notice period has not ended")
	}
	amt := c.amount
	// state first, then the transfer
	b.contributions.Remove(key)
	b.pot -= amt
	totalHeld -= amt
	send(cur, to, amt)
	chain.Emit("Withdrawn", "id", utoa(id), "funder", key, "amount", itoa(amt))
	return amt
}

func send(cur realm, to address, amt int64) {
	if amt <= 0 {
		return
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.Coins{chain.Coin{Denom: Denom, Amount: amt}})
}
