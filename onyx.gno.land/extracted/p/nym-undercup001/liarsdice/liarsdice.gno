// Package liarsdice holds the bidding rules of liar's dice, with ones wild.
//
// Every player hides their dice. In turn, players bid on how many dice on the
// whole table show a face ("at least seven 4s"). Each bid must raise the last
// one; instead of raising, a player may call the last bid a lie. Then every
// hand is shown: ones count as any face (they are "wild"), and either the
// bidder or the caller loses a die.
//
// Raising follows the common tavern (Perudo) rules for wild ones:
//
//   - The opening bid of a round may be on any face but 1.
//   - Between two faces other than 1: bid more dice, or the same number of
//     dice on a higher face.
//   - Onto 1s from another face: at least half as many dice, rounded up
//     (five 3s can be raised to three 1s).
//   - Between two bids on 1s: more dice.
//   - Off 1s onto another face: at least twice as many dice, plus one
//     (three 1s can be raised to seven 5s).
//
// The package is pure: it keeps no state and knows nothing about turns,
// players or money.
package liarsdice

import (
	"errors"
	"strconv"
)

var (
	ErrBadFace     = errors.New("liarsdice: face must be 1 to 6")
	ErrBadQty      = errors.New("liarsdice: quantity must be at least 1")
	ErrTooMany     = errors.New("liarsdice: quantity is more than the dice on the table")
	ErrOpenOnes    = errors.New("liarsdice: the opening bid cannot be on 1s")
	ErrNotARaise   = errors.New("liarsdice: bid more dice, or the same number on a higher face")
	ErrOnesTooLow  = errors.New("liarsdice: moving onto 1s needs at least half as many dice, rounded up")
	ErrOnesNoRaise = errors.New("liarsdice: a bid on 1s must be raised with more 1s")
	ErrOffOnes     = errors.New("liarsdice: leaving 1s needs at least twice as many dice, plus one")
)

// Bid claims that at least Qty dice on the table show Face. The zero Bid
// means nobody has bid yet this round.
type Bid struct {
	Qty  int
	Face int
}

// IsZero reports whether no bid has been made.
func (b Bid) IsZero() bool { return b.Qty == 0 && b.Face == 0 }

// String writes a bid as "7×4".
func (b Bid) String() string {
	if b.IsZero() {
		return "no bid"
	}
	return strconv.Itoa(b.Qty) + "×" + strconv.Itoa(b.Face)
}

// Check reports whether next may follow prev on a table holding total dice.
// prev is the zero Bid for an opening bid.
func Check(prev, next Bid, total int) error {
	if next.Face < 1 || next.Face > 6 {
		return ErrBadFace
	}
	if next.Qty < 1 {
		return ErrBadQty
	}
	if next.Qty > total {
		return ErrTooMany
	}
	if prev.IsZero() {
		if next.Face == 1 {
			return ErrOpenOnes
		}
		return nil
	}
	switch {
	case prev.Face != 1 && next.Face != 1:
		if next.Qty > prev.Qty || (next.Qty == prev.Qty && next.Face > prev.Face) {
			return nil
		}
		return ErrNotARaise
	case prev.Face != 1 && next.Face == 1:
		if next.Qty >= (prev.Qty+1)/2 {
			return nil
		}
		return ErrOnesTooLow
	case prev.Face == 1 && next.Face == 1:
		if next.Qty > prev.Qty {
			return nil
		}
		return ErrOnesNoRaise
	default: // off 1s
		if next.Qty >= 2*prev.Qty+1 {
			return nil
		}
		return ErrOffOnes
	}
}

// Count returns how many dice in hands count toward face: the dice showing
// face, plus the 1s when face is not 1.
func Count(hands [][]int, face int) int {
	n := 0
	for _, hand := range hands {
		for _, d := range hand {
			if d == face || (d == 1 && face != 1) {
				n++
			}
		}
	}
	return n
}

// Holds reports whether bid is true for hands.
func Holds(bid Bid, hands [][]int) bool {
	return Count(hands, bid.Face) >= bid.Qty
}

// Lowest returns, for each face, the smallest quantity that may follow prev
// on a table holding total dice, or 0 when no bid on that face is possible.
// The result is indexed by face, so Lowest(...)[4] is for 4s; index 0 is
// unused. Clients use it to show which bids are still open.
func Lowest(prev Bid, total int) [7]int {
	var out [7]int
	for face := 1; face <= 6; face++ {
		for qty := 1; qty <= total; qty++ {
			if Check(prev, Bid{Qty: qty, Face: face}, total) == nil {
				out[face] = qty
				break
			}
		}
	}
	return out
}
