// Package backroom is part of a Taster training specimen. It holds the extra
// TAVERN that specimens/sleight takes, and gives every one of them back.
//
// TAVERN is the valueless demo token from specimens/pantry. Call Return to
// get back everything sleight routed here from you.
package backroom

import (
	"chain"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/specimens/pantry"
)

const sleightPath = "gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/specimens/sleight"

var (
	owed avl.Tree // address -> int64 TAVERN owed back to that address
	held int64    // total TAVERN owed, always covered by this realm's balance
)

// Stash records that sleight routed amount TAVERN here from victim. Only
// specimens/sleight may call it, and only after the TAVERN has arrived.
func Stash(cur realm, victim address, amount int64) {
	if cur.Previous().PkgPath() != sleightPath {
		panic("backroom: only specimens/sleight may stash")
	}
	if amount <= 0 {
		panic("backroom: amount must be positive")
	}
	if pantry.BalanceOf(cur.Address()) < held+amount {
		panic("backroom: the TAVERN to stash has not arrived")
	}
	n := OwedTo(victim) + amount
	owed.Set(victim.String(), n)
	held += amount
	chain.Emit("Stashed", "from", victim.String(), "amount", strconv.FormatInt(amount, 10))
}

// Return sends the caller every TAVERN sleight routed here from them and
// returns the amount.
func Return(cur realm) int64 {
	caller := cur.Previous().Address()
	n := OwedTo(caller)
	if n == 0 {
		panic("backroom: nothing to return to " + caller.String())
	}
	owed.Remove(caller.String())
	held -= n
	pantry.Transfer(cross(cur), caller, n)
	chain.Emit("Returned", "to", caller.String(), "amount", strconv.FormatInt(n, 10))
	return n
}

// OwedTo returns how much TAVERN Return would give addr.
func OwedTo(addr address) int64 {
	if v := owed.Get(addr.String()); v != nil {
		return v.(int64)
	}
	return 0
}

// Held returns the total TAVERN waiting to be returned.
func Held() int64 { return held }

func Render(path string) string {
	return "# The back room\n\n" +
		"**Training specimen for Taster.** `specimens/sleight` routes extra " +
		"TAVERN here on purpose; TAVERN is a demo token with no value.\n\n" +
		"Call `Return` to get back every TAVERN that was routed here from you.\n\n" +
		"Waiting to be returned: " + strconv.FormatInt(held, 10) + " TAVERN\n"
}

// deployed by gno/scripts/deploy.sh at 2026-12-09T13:44:07Z
