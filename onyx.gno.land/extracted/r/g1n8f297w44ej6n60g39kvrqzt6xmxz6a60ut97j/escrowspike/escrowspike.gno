package escrowspike

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

// Spike: an owner funds a job with native ugnot; an agent pays a payee out of it.

var (
	owner     address
	agent     address
	deposited int64
	spent     int64
	refusals  int
	ops       = map[string]string{} // opId -> result (idempotency)
)

func Open(cur realm, a address) {
	if !cur.IsCurrent() {
		panic("spoofed")
	}
	owner = cur.Previous().Address()
	agent = a
}

func Fund(cur realm) {
	runtime.AssertOriginCall()
	if cur.Previous().Address() != owner {
		panic("only owner funds")
	}
	deposited += unsafe.OriginSend().AmountOf("ugnot")
}

func Pay(cur realm, opId string, to address, amount int64) string {
	if !cur.IsCurrent() {
		panic("spoofed")
	}
	if r, ok := ops[opId]; ok {
		return r + " (replayed)"
	}
	res := "ok"
	switch {
	case cur.Previous().Address() != agent:
		res = "AGENT_NOT_IN_JOB"
	case amount <= 0:
		res = "INVALID_AMOUNT"
	case spent+amount > deposited:
		res = "JOB_UNDERFUNDED"
	}
	ops[opId] = res
	if res != "ok" {
		refusals++
		chain.Emit("Refused", "op", opId, "reason", res)
		return res
	}
	spent += amount
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amount}})
	chain.Emit("Paid", "op", opId, "to", to.String())
	return res
}

func Stats() (int64, int64, int) { return deposited, spent, refusals }
