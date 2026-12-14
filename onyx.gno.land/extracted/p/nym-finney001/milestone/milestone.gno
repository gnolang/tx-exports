// Package milestone keeps an append-only register of addresses that
// marked a moment on-chain, such as "I was here for Day 100".
//
// Each address can claim once. Claims get a serial number in the order
// they arrive, starting at 1. Looking up a claim by address or serial,
// and paging through claims newest first, are O(log n), so a register
// stays cheap to use however many people join.
//
// The package holds no state of its own. A realm creates a Register with
// New and decides who may call Add and when. The policy (who can claim,
// for what) stays in the realm; the bookkeeping lives here, so any realm
// can reuse it for its own badges, attendance lists or launch walls.
//
//	var guests = milestone.New()
//
//	func SignIn(cur realm) {
//		c, err := guests.Add(cur.Previous().Address(), runtime.ChainHeight(), time.Now(), "")
//		if err != nil {
//			panic(err)
//		}
//		// c.Serial is 1 for the first guest, 2 for the second, ...
//	}
package milestone

import (
	"errors"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

var (
	ErrInvalidAddress = errors.New("milestone: invalid address")
	ErrAlreadyClaimed = errors.New("milestone: this address has already claimed")
)

// serialWidth is the zero-padded width of serial keys. Ten digits keep
// keys sorted in claim order up to 9,999,999,999 claims.
const serialWidth = 10

// Claim is one entry in a Register.
type Claim struct {
	Serial int       // 1 for the first claim, 2 for the second, and so on
	Addr   address   // the address that claimed
	Height int64     // block height of the claim
	Time   time.Time // block time of the claim
	Note   string    // optional value set by the realm, which validates it
}

// Register is an append-only set of claims, one per address.
// The zero value is an empty register ready to use.
type Register struct {
	byAddr   avl.Tree // address string -> *Claim
	bySerial avl.Tree // zero-padded serial -> *Claim
}

// New returns an empty Register.
func New() *Register {
	return &Register{}
}

// Add records a claim for addr and returns it. It fails when addr is not
// a valid address or has already claimed. Claims are never removed.
func (r *Register) Add(addr address, height int64, t time.Time, note string) (*Claim, error) {
	if !addr.IsValid() {
		return nil, ErrInvalidAddress
	}
	key := addr.String()
	if r.byAddr.Has(key) {
		return nil, ErrAlreadyClaimed
	}
	c := &Claim{
		Serial: r.bySerial.Size() + 1,
		Addr:   addr,
		Height: height,
		Time:   t,
		Note:   note,
	}
	r.byAddr.Set(key, c)
	r.bySerial.Set(serialKey(c.Serial), c)
	return c, nil
}

// Has reports whether addr has claimed.
func (r *Register) Has(addr address) bool {
	return r.byAddr.Has(addr.String())
}

// Get returns the claim made by addr, if any.
func (r *Register) Get(addr address) (Claim, bool) {
	v := r.byAddr.Get(addr.String())
	if v == nil {
		return Claim{}, false
	}
	return *v.(*Claim), true
}

// BySerial returns the claim with the given serial number, if any.
func (r *Register) BySerial(serial int) (Claim, bool) {
	if serial < 1 || serial > r.Size() {
		return Claim{}, false
	}
	v := r.bySerial.Get(serialKey(serial))
	if v == nil {
		return Claim{}, false
	}
	return *v.(*Claim), true
}

// Size returns the number of claims.
func (r *Register) Size() int {
	return r.bySerial.Size()
}

// Latest returns up to count claims, newest first, after skipping the
// offset newest ones. Paging with Latest(0, n), Latest(n, n), ... walks
// the whole register. It returns an empty slice when the page is empty.
// The claims are copies, so callers can't change the register.
func (r *Register) Latest(offset, count int) []Claim {
	out := []Claim{}
	if offset < 0 || count <= 0 || offset >= r.Size() {
		return out
	}
	r.bySerial.ReverseIterateByOffset(offset, count, func(_ string, v any) bool {
		out = append(out, *v.(*Claim))
		return false // keep going
	})
	return out
}

// Pages returns how many pages of perPage claims the register fills.
func (r *Register) Pages(perPage int) int {
	if perPage <= 0 {
		return 0
	}
	return (r.Size() + perPage - 1) / perPage
}

// serialKey zero-pads a serial so that keys sort in claim order.
func serialKey(serial int) string {
	s := strconv.Itoa(serial)
	for len(s) < serialWidth {
		s = "0" + s
	}
	return s
}
