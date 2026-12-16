// Package imprest keeps petty cash books on Gno.land.
//
// An owner opens a book, lists the suppliers her staff may pay, and gives
// each staff member a card. A card is a Gno session key created by the owner
// with MsgCreateSession: the chain limits what it may spend each day
// (SpendLimit and SpendPeriod), when it stops working (ExpiresAt) and which
// realm it may call (AllowPaths). This realm adds the rules the chain cannot
// know: which suppliers, how much per payment, and what each payment was for.
//
// Money never rests here. A card payment leaves the owner's wallet in the
// card's own transaction, passes through this realm and lands at the supplier
// in the same call.
package imprest

import (
	"chain/runtime"
	"errors"

	"gno.land/p/nt/avl/v0"
)

var (
	ErrCardCannotManage = errors.New("imprest: a card cannot change the book")
	ErrNotACard         = errors.New("imprest: this action needs a card")
	ErrUnknownCard      = errors.New("imprest: card not in this book")
	ErrRetiredCard      = errors.New("imprest: card retired")
	ErrNoBook           = errors.New("imprest: no book for this owner")
	ErrBookExists       = errors.New("imprest: book already open")
	ErrBadName          = errors.New("imprest: name must be 1 to 48 characters")
	ErrBadAddress       = errors.New("imprest: not a valid g1 address")
	ErrCardExists       = errors.New("imprest: card already in this book")
	ErrUnlistedSupplier = errors.New("imprest: supplier not on the list")
	ErrOverCap          = errors.New("imprest: over this supplier's cap")
	ErrNoPurpose        = errors.New("imprest: say what it was for (3 to 80 characters)")
	ErrBadReceipt       = errors.New("imprest: receipt fingerprint must be 64 hex characters")
	ErrSendMismatch     = errors.New("imprest: attached ugnot must equal the amount")
	ErrNotDirect        = errors.New("imprest: call directly, not through another realm")
	ErrBadAmount        = errors.New("imprest: amount must be above zero")
	ErrNoRequest        = errors.New("imprest: request not found or closed")
	ErrBookFull         = errors.New("imprest: this book has reached its limit")
	ErrPayoutMismatch   = errors.New("imprest: payout did not leave the realm in full")
)

// Limits keep a book readable and its storage cost predictable.
const (
	maxSuppliers = 64
	maxCards     = 64
	maxOpenReqs  = 32
	pageSize     = 20
)

type Supplier struct {
	Addr  address
	Name  string
	Cap   int64 // largest single payment, in ugnot
	Paid  int64 // ugnot paid to this supplier over the book's life
	Count int
}

type Card struct {
	Addr    address // the session key's address
	Label   string  // who holds it and what for, e.g. "Tunde, market runs"
	Retired bool
	Paid    int64
	Count   int
	Issued  int64 // block height
}

type Payment struct {
	Seq      int
	Day      string // YYYY-MM-DD, UTC block time
	Card     address
	Supplier address
	Amount   int64
	Purpose  string
	Receipt  string // SHA-256 of the receipt photo, hex; the photo itself never leaves the phone
	Height   int64
	ViaOwner bool // paid by the owner approving a request
	ReqID    int  // request that led to this payment, 0 if none
}

type Request struct {
	ID       int
	Card     address
	Supplier address
	Name     string
	Amount   int64
	Purpose  string
	Status   string // open | approved | declined
	Height   int64
	Closed   int64
}

type Book struct {
	Owner     address
	Name      string
	Opened    int64
	Suppliers *avl.Tree // supplier address -> *Supplier
	Cards     *avl.Tree // card address -> *Card
	Ledger    *avl.Tree // pad(page) -> *ledgerPage, see ledger.gno
	Days      *avl.Tree // "YYYY-MM-DD" -> first line of that day
	Requests  *avl.Tree // pad(id) -> *Request
	NextPay   int
	NextReq   int
	OpenReqs  int
	Paid      int64
}

var (
	books      avl.Tree // owner address -> *Book
	totalPaid  int64
	totalCount int
	totalCards int
)

func bookOf(owner address) *Book {
	v := books.Get(owner.String())
	if v == nil {
		panic(ErrNoBook)
	}
	return v.(*Book)
}

// sessionCard reports the card address when the transaction was signed by a
// session key. The chain sets this; nothing in the call can fake it.
func sessionCard() (address, bool) {
	addr, _, _, isSession := runtime.GetSessionInfo()
	return addr, isSession
}

// mustOwner allows only the owner's own master key, called directly.
func mustOwner(cur realm) *Book {
	if !cur.Previous().IsUserCall() {
		panic(ErrNotDirect)
	}
	if _, isCard := sessionCard(); isCard {
		panic(ErrCardCannotManage)
	}
	return bookOf(cur.Previous().Address())
}

// mustCard allows only a registered, active card of the caller's book.
// A session key signs as its master, so the caller address is the owner and
// the card is read from the session info.
func mustCard(cur realm) (*Book, *Card) {
	if !cur.Previous().IsUserCall() {
		panic(ErrNotDirect)
	}
	cardAddr, isCard := sessionCard()
	if !isCard {
		panic(ErrNotACard)
	}
	b := bookOf(cur.Previous().Address())
	return b, activeCard(b, cardAddr)
}

func activeCard(b *Book, cardAddr address) *Card {
	v := b.Cards.Get(cardAddr.String())
	if v == nil {
		panic(ErrUnknownCard)
	}
	c := v.(*Card)
	if c.Retired {
		panic(ErrRetiredCard)
	}
	return c
}
