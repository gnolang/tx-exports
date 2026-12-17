package pickproof

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

// Enter registers the caller. It must be a direct call from a wallet, sending
// exactly the round's deposit (nothing if the deposit is zero).
func Enter(cur realm, id string) {
	// Payment check. These two steps are a pair: IsUserCall guarantees the
	// -send coins landed at this realm, so OriginSend matches what we hold.
	if !cur.Previous().IsUserCall() {
		panic("enter directly from your wallet")
	}
	sent := unsafe.OriginSend()

	r := mustGet(id)
	now := time.Now().Unix()
	if r.State != StateRegistrationOpen || now >= r.RegEnd {
		panic("registration is closed")
	}
	if !exactDeposit(sent, r.Deposit) {
		panic("send exactly " + strconv.FormatInt(r.Deposit, 10) + denom)
	}
	caller := cur.Previous().Address()
	if r.entered.Has(caller.String()) {
		panic("this address has already entered")
	}
	if len(r.Entries) >= MaxEntries {
		panic("round is full")
	}
	r.entered.Set(caller.String(), true)
	r.Entries = append(r.Entries, caller)
	r.EnteredAt = append(r.EnteredAt, now)

	var ui *userIndex
	if v := byUser.Get(caller.String()); v != nil {
		ui = v.(*userIndex)
	} else {
		ui = &userIndex{}
		byUser.Set(caller.String(), ui)
	}
	ui.RoundIDs = append(ui.RoundIDs, id)
	chain.Emit("Entered", "id", id, "entrant", caller.String())
}

func exactDeposit(sent chain.Coins, deposit int64) bool {
	if deposit == 0 {
		return len(sent) == 0 || (len(sent) == 1 && sent[0].Amount == 0)
	}
	return len(sent) == 1 && sent[0].Denom == denom && sent[0].Amount == deposit
}

// HasEntered reports whether addr entered round id.
func HasEntered(id string, addr address) bool {
	return mustGet(id).entered.Has(addr.String())
}
