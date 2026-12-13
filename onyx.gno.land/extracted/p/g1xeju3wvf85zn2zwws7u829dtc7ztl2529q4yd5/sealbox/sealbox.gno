// Package sealbox is the bookkeeping behind a box of coins: seal, top up,
// open. It holds no coins and knows nothing about NFTs, so every rule can be
// unit-tested; a realm pairs it with a coin balance and a token ledger.
//
// Rules the ledger enforces:
//   - a box is sealed with at least the ledger's minimum amount
//   - top-ups add a positive amount; sums are checked for overflow
//   - a box opens once, never before its not-before height
//   - opening deletes the box and lowers the running total before the
//     caller moves any coins
package sealbox

import (
	"errors"
	"math/overflow"
	"strconv"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
)

// MaxNoteLen is the longest note, in characters.
const MaxNoteLen = 140

var (
	ErrBelowMinimum  = errors.New("sealbox: amount is below the minimum")
	ErrZeroAmount    = errors.New("sealbox: amount must be positive")
	ErrNoteTooLong   = errors.New("sealbox: note is longer than 140 characters")
	ErrBadNotBefore  = errors.New("sealbox: notBefore must be zero or a positive block height")
	ErrUnknownBox    = errors.New("sealbox: box not found")
	ErrTooEarly      = errors.New("sealbox: box cannot be opened before its not-before height")
	ErrOverflow      = errors.New("sealbox: amount overflows")
	ErrInvalidSealer = errors.New("sealbox: invalid sealer address")
)

// Box is a read-only copy of one box.
type Box struct {
	ID        uint64
	Amount    int64 // ugnot
	Sealer    address
	SealedAt  int64 // block height
	NotBefore int64 // block height; 0 means no lock
	Note      string
	TopUps    int
}

// Ledger tracks live boxes and the total they hold.
type Ledger struct {
	minAmount int64
	boxes     avl.Tree // key(id) -> *Box
	lastID    uint64
	total     int64
	opened    int
}

// NewLedger returns a ledger whose boxes hold at least minAmount.
func NewLedger(minAmount int64) *Ledger {
	if minAmount <= 0 {
		panic("sealbox: minimum must be positive")
	}
	return &Ledger{minAmount: minAmount}
}

// Seal records a new box and returns its id, starting at 1.
func (l *Ledger) Seal(sealer address, amount int64, note string, notBefore, height int64) (uint64, error) {
	if !sealer.IsValid() {
		return 0, ErrInvalidSealer
	}
	if amount < l.minAmount {
		return 0, ErrBelowMinimum
	}
	note = strings.TrimSpace(note)
	if utf8.RuneCountInString(note) > MaxNoteLen {
		return 0, ErrNoteTooLong
	}
	if notBefore < 0 {
		return 0, ErrBadNotBefore
	}
	total, ok := overflow.Add64(l.total, amount)
	if !ok {
		return 0, ErrOverflow
	}

	l.lastID++
	b := &Box{
		ID:        l.lastID,
		Amount:    amount,
		Sealer:    sealer,
		SealedAt:  height,
		NotBefore: notBefore,
		Note:      note,
	}
	l.boxes.Set(key(b.ID), b)
	l.total = total
	return b.ID, nil
}

// TopUp adds amount to a live box and returns its new amount.
func (l *Ledger) TopUp(id uint64, amount int64) (int64, error) {
	if amount <= 0 {
		return 0, ErrZeroAmount
	}
	b := l.get(id)
	if b == nil {
		return 0, ErrUnknownBox
	}
	boxAmt, ok1 := overflow.Add64(b.Amount, amount)
	total, ok2 := overflow.Add64(l.total, amount)
	if !ok1 || !ok2 {
		return 0, ErrOverflow
	}
	b.Amount = boxAmt
	b.TopUps++
	l.total = total
	return boxAmt, nil
}

// Open deletes a box and returns what it held. The caller must pay that
// amount out after this returns, and must check who is allowed to open.
func (l *Ledger) Open(id uint64, height int64) (int64, error) {
	b := l.get(id)
	if b == nil {
		return 0, ErrUnknownBox
	}
	if height < b.NotBefore {
		return 0, ErrTooEarly
	}
	l.boxes.Remove(key(id))
	l.total -= b.Amount
	l.opened++
	return b.Amount, nil
}

// Get returns a copy of a live box.
func (l *Ledger) Get(id uint64) (Box, bool) {
	b := l.get(id)
	if b == nil {
		return Box{}, false
	}
	return *b, true
}

// Total returns the ugnot held across all live boxes.
func (l *Ledger) Total() int64 { return l.total }

// Live returns the number of unopened boxes.
func (l *Ledger) Live() int { return l.boxes.Size() }

// Opened returns how many boxes have been opened.
func (l *Ledger) Opened() int { return l.opened }

// LastID returns the id of the newest box ever sealed, open or not.
func (l *Ledger) LastID() uint64 { return l.lastID }

// MinAmount returns the smallest box allowed.
func (l *Ledger) MinAmount() int64 { return l.minAmount }

// IterateNewest calls fn on live boxes from newest to oldest until fn
// returns true.
func (l *Ledger) IterateNewest(fn func(b Box) bool) {
	l.boxes.ReverseIterate("", "", func(_ string, v any) bool {
		return fn(*v.(*Box))
	})
}

func (l *Ledger) get(id uint64) *Box {
	v := l.boxes.Get(key(id))
	if v == nil {
		return nil
	}
	return v.(*Box)
}

// key pads ids so the tree iterates in numeric order.
func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	return strings.Repeat("0", 20-len(s)) + s
}
