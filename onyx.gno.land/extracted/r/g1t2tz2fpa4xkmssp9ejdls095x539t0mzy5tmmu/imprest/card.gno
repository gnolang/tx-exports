package imprest

import (
	"chain"
	"chain/runtime"
	"time"
)

// Card actions. Each one needs a session key registered in the caller's
// book. By the time this code runs, the chain has already checked the card's
// daily float (network fee included), its end date and that it may call only
// this realm.

// Pay sends amount ugnot from the owner's wallet to a listed supplier.
// Attach exactly amount ugnot. receipt is optional: the SHA-256 of the
// receipt photo, computed on the phone.
func Pay(cur realm, supplier address, amount int64, purpose, receipt string) {
	b, c := mustCard(cur)
	pay(cur, b, c, supplier, amount, purpose, receipt)
}

// pay holds the realm's own checks for a card payment. Pay calls it once the
// chain and mustCard have accepted the card.
func pay(cur realm, b *Book, c *Card, supplier address, amount int64, purpose, receipt string) {
	v := b.Suppliers.Get(supplier.String())
	if v == nil {
		panic(ErrUnlistedSupplier)
	}
	s := v.(*Supplier)
	if amount <= 0 {
		panic(ErrBadAmount)
	}
	if amount > s.Cap {
		panic(ErrOverCap)
	}
	purpose = checkPurpose(purpose)
	receipt = checkReceipt(receipt)
	takeExact(amount)
	forward(cur, supplier, amount)
	s.Paid += amount
	s.Count++
	c.Paid += amount
	c.Count++
	record(b, c.Addr, supplier, amount, purpose, receipt, false, 0)
	chain.Emit("Paid", "owner", b.Owner.String(), "card", c.Addr.String(),
		"supplier", supplier.String(), "amount", i64toa(amount))
}

// Ask files a request for the owner to pay what the card may not: an
// unlisted supplier or an amount over the cap. No money moves until the owner
// approves.
func Ask(cur realm, supplier address, name string, amount int64, purpose string) {
	b, c := mustCard(cur)
	ask(b, c, supplier, name, amount, purpose)
}

func ask(b *Book, c *Card, supplier address, name string, amount int64, purpose string) {
	checkAddr(supplier)
	if amount <= 0 {
		panic(ErrBadAmount)
	}
	if b.OpenReqs >= maxOpenReqs {
		panic(ErrBookFull)
	}
	name = checkName(name)
	purpose = checkPurpose(purpose)
	b.NextReq++
	b.OpenReqs++
	b.Requests.Set(pad(b.NextReq), &Request{ID: b.NextReq, Card: c.Addr, Supplier: supplier,
		Name: name, Amount: amount, Purpose: purpose, Status: "open",
		Height: runtime.ChainHeight()})
	chain.Emit("RequestFiled", "owner", b.Owner.String(), "card", c.Addr.String(), "id", itoa(b.NextReq))
}

func record(b *Book, card, supplier address, amount int64, purpose, receipt string, viaOwner bool, reqID int) {
	b.NextPay++
	p := &Payment{Seq: b.NextPay, Day: today(), Card: card, Supplier: supplier,
		Amount: amount, Purpose: purpose, Receipt: receipt,
		Height: runtime.ChainHeight(), ViaOwner: viaOwner, ReqID: reqID}
	b.Payments.Set(pad(p.Seq), p)
	b.ByDay.Set(p.Day+"/"+pad(p.Seq), p)
	b.Paid += amount
	totalPaid += amount
	totalCount++
}

func today() string {
	return time.Now().UTC().Format("2006-01-02")
}
