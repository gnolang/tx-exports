// Package trackrecord is a Parley offer rule: only people who have already
// finished deals on Parley may send an offer.
//
// A finished deal is one that was paid: Parley counts it, for the payer and
// the payee, when the payment is released or claimed. A refunded deal does
// not count. The count is read from Parley itself, so nobody can write it.
//
// Each owner sets how many finished deals they require. It applies to every
// request of theirs that names this rule. With nothing set, one is required.
//
// Two things to know before relying on it:
//
//   - On a new market nobody has a finished deal yet, so the first requests
//     cannot use this rule.
//   - Two people who work together can finish small deals with each other
//     to build a count. The count shows deals were paid, not who is honest.
//
// This realm holds no coins.
package trackrecord

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g15hukngnyq3n6fyzsty4ajn5jg2c5u8tga5q55e/parleytest/parley"
)

const (
	// DefaultMinimum is what an owner who has set nothing requires.
	DefaultMinimum = 1
	// MaxMinimum is the most an owner can require.
	MaxMinimum = 1000
)

var minimums avl.Tree // owner -> int

func init(cur realm) {
	parley.RegisterOfferRule(cross(cur), Check)
}

// Check is the offer rule. It reports whether the person trying to offer
// has finished at least as many deals as the request's owner requires.
func Check(q parley.OfferQuery) bool {
	return parley.Completed(q.Filler) >= MinimumOf(q.Owner)
}

// SetMinimum sets how many finished deals the caller requires, from 1 to
// MaxMinimum.
func SetMinimum(cur realm, deals int) {
	if len(unsafe.OriginSend()) != 0 {
		panic("this call takes no coins")
	}
	if deals < 1 || deals > MaxMinimum {
		panic("the minimum must be from 1 to " + strconv.Itoa(MaxMinimum))
	}
	owner := cur.Previous().Address()
	minimums.Set(owner.String(), deals)
	chain.Emit("MinimumSet", "owner", owner.String(), "deals", strconv.Itoa(deals))
}

// MinimumOf is how many finished deals owner requires.
func MinimumOf(owner address) int {
	v := minimums.Get(owner.String())
	if v == nil {
		return DefaultMinimum
	}
	return v.(int)
}

// Render explains what this realm is.
func Render(_ string) string {
	return "# Parley offer rule: track record\n\n" +
		"Only people who have already finished deals on Parley may send an offer.\n\n" +
		"A finished deal is one that was paid. Parley keeps the count; nobody can write it. " +
		"Each owner sets how many they require with `SetMinimum`. With nothing set, one is required.\n\n" +
		"The count shows that deals were paid. It does not show who is honest: " +
		"two people who work together can finish small deals with each other.\n"
}
