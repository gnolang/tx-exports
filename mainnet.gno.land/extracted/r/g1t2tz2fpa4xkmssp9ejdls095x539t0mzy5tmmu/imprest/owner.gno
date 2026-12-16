package imprest

import (
	"chain"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
)

// Owner actions. Each one refuses a card: a session key can never change the
// book that limits it.

// OpenBook starts a petty cash book for the caller.
func OpenBook(cur realm, name string) {
	if !cur.Previous().IsUserCall() {
		panic(ErrNotDirect)
	}
	if _, isCard := sessionCard(); isCard {
		panic(ErrCardCannotManage)
	}
	owner := cur.Previous().Address()
	if books.Has(owner.String()) {
		panic(ErrBookExists)
	}
	books.Set(owner.String(), &Book{
		Owner:     owner,
		Name:      checkName(name),
		Opened:    runtime.ChainHeight(),
		Suppliers: avl.NewTree(),
		Cards:     avl.NewTree(),
		Ledger:    avl.NewTree(),
		Days:      avl.NewTree(),
		Requests:  avl.NewTree(),
	})
	chain.Emit("BookOpened", "owner", owner.String())
}

// AddSupplier lists a supplier, or changes the name and cap of one already
// listed. capUgnot is the largest single payment a card may make to it.
func AddSupplier(cur realm, addr address, name string, capUgnot int64) {
	b := mustOwner(cur)
	checkAddr(addr)
	if capUgnot <= 0 {
		panic(ErrBadAmount)
	}
	name = checkName(name)
	if v := b.Suppliers.Get(addr.String()); v != nil {
		s := v.(*Supplier)
		s.Name = name
		s.Cap = capUgnot
	} else {
		if b.Suppliers.Size() >= maxSuppliers {
			panic(ErrBookFull)
		}
		b.Suppliers.Set(addr.String(), &Supplier{Addr: addr, Name: name, Cap: capUgnot})
	}
	chain.Emit("SupplierListed", "owner", b.Owner.String(), "supplier", addr.String(), "cap", i64toa(capUgnot))
}

// RemoveSupplier takes a supplier off the list. Past payments stay in the book.
func RemoveSupplier(cur realm, addr address) {
	b := mustOwner(cur)
	if _, removed := b.Suppliers.Remove(addr.String()); !removed {
		panic(ErrUnlistedSupplier)
	}
	chain.Emit("SupplierRemoved", "owner", b.Owner.String(), "supplier", addr.String())
}

// RegisterCard adds a card to the book. The web app sends it in the same
// transaction as the /auth.m_create_session message that creates the key, so
// the card and its daily limit appear together or not at all.
func RegisterCard(cur realm, cardAddr address, label string) {
	b := mustOwner(cur)
	checkAddr(cardAddr)
	if cardAddr == b.Owner {
		panic(ErrBadAddress)
	}
	if b.Cards.Has(cardAddr.String()) {
		panic(ErrCardExists)
	}
	if b.Cards.Size() >= maxCards {
		panic(ErrBookFull)
	}
	b.Cards.Set(cardAddr.String(), &Card{Addr: cardAddr, Label: checkName(label), Issued: runtime.ChainHeight()})
	totalCards++
	chain.Emit("CardIssued", "owner", b.Owner.String(), "card", cardAddr.String())
}

// RetireCard stops a card in this book. The web app sends it together with
// /auth.m_revoke_session, so the chain forgets the key as well.
func RetireCard(cur realm, cardAddr address) {
	b := mustOwner(cur)
	v := b.Cards.Get(cardAddr.String())
	if v == nil {
		panic(ErrUnknownCard)
	}
	v.(*Card).Retired = true
	chain.Emit("CardRetired", "owner", b.Owner.String(), "card", cardAddr.String())
}

// Approve pays an open request from the owner's own wallet: attach exactly
// the requested amount. With listSupplier, the supplier is also added to the
// list with capUgnot as its cap, so the card can pay it next time.
func Approve(cur realm, id int, listSupplier bool, capUgnot int64) {
	b := mustOwner(cur)
	r := openRequest(b, id)
	takeExact(r.Amount)
	if listSupplier {
		if capUgnot <= 0 {
			panic(ErrBadAmount)
		}
		if v := b.Suppliers.Get(r.Supplier.String()); v != nil {
			v.(*Supplier).Cap = capUgnot
		} else {
			if b.Suppliers.Size() >= maxSuppliers {
				panic(ErrBookFull)
			}
			b.Suppliers.Set(r.Supplier.String(), &Supplier{Addr: r.Supplier, Name: r.Name, Cap: capUgnot})
		}
	}
	forward(cur, r.Supplier, r.Amount)
	closeRequest(b, r, "approved")
	if v := b.Suppliers.Get(r.Supplier.String()); v != nil {
		s := v.(*Supplier)
		s.Paid += r.Amount
		s.Count++
	}
	if v := b.Cards.Get(r.Card.String()); v != nil {
		c := v.(*Card)
		c.Paid += r.Amount
		c.Count++
	}
	record(b, r.Card, r.Supplier, r.Amount, r.Purpose, "", true, r.ID)
	chain.Emit("RequestApproved", "owner", b.Owner.String(), "id", itoa(id), "amount", i64toa(r.Amount))
}

// Decline closes an open request. No money moves.
func Decline(cur realm, id int) {
	b := mustOwner(cur)
	r := openRequest(b, id)
	closeRequest(b, r, "declined")
	chain.Emit("RequestDeclined", "owner", b.Owner.String(), "id", itoa(id))
}

func openRequest(b *Book, id int) *Request {
	v := b.Requests.Get(pad(id))
	if v == nil {
		panic(ErrNoRequest)
	}
	r := v.(*Request)
	if r.Status != "open" {
		panic(ErrNoRequest)
	}
	return r
}

func closeRequest(b *Book, r *Request, status string) {
	r.Status = status
	r.Closed = runtime.ChainHeight()
	b.OpenReqs--
}
