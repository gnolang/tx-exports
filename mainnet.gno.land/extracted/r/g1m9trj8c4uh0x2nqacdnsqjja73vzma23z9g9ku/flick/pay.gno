package flick

import (
	"chain"
	"strconv"
)

// Pay forwards the attached ugnot to `to` in the same transaction and records
// it under (to, ref), so a "pay me" link can show that it was paid. Payments
// under the same reference add up; nothing is held by the realm. Records
// untouched for 90 days may be pruned.
func Pay(cur realm, to address, ref string) {
	pay(cur, to, ref, -1)
}

// PayIfUnchanged settles a fixed request only against the total the payer
// reviewed. Two wallets may have both read that total before either signed.
func PayIfUnchanged(cur realm, to address, ref string, expectedTotal int64) {
	if expectedTotal < 0 {
		panic("invalid payment total")
	}
	pay(cur, to, ref, expectedTotal)
}

func pay(cur realm, to address, ref string, expectedTotal int64) {
	assertOpen()
	sent := receiveUgnot(cur)
	if sent < limits.MinAmount {
		panic("amount below minimum: " + itoa(limits.MinAmount) + "ugnot")
	}
	mustRecipient(cur, to)
	ref = mustRef(ref)
	payer := cur.Previous().Address()

	key := to.String() + "/" + ref
	var p Payment
	if v, ok := payments.get(key); ok {
		p = decodePayment(v)
	}
	if expectedTotal >= 0 && p.Total != expectedTotal {
		panic("payment total changed")
	}
	p.Total += sent
	p.Count++
	p.LastPayer = payer
	p.LastAt = now()
	t := p.LastAt
	payments.setPruning(key, encodePayment(p), func(v string) bool { return t-leadingInt(v) > paymentTTL })
	noteDelivery(sent)

	send(cur, to, sent)
	chain.Emit("Paid",
		"to", to.String(),
		"ref", ref,
		"payer", payer.String(),
		"amount", strconv.FormatInt(sent, 10),
	)
}
