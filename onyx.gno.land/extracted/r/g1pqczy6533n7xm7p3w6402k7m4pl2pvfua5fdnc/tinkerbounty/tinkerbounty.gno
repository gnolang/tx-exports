// Package tinkerbounty is the demo realm: it pays 1 GNOT, once, to any
// builder with at least one confirmed ship on Tinker. It reads Tinker's
// registry with one on-chain call and trusts nothing else.
package tinkerbounty

import (
	"chain"
	"chain/banker"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1pqczy6533n7xm7p3w6402k7m4pl2pvfua5fdnc/tinker"
)

const reward = 1_000_000 // 1 GNOT

var claimed = avl.NewTree() // address -> claim height

// Claim pays the reward to the caller if Tinker shows a confirmed ship.
func Claim(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("users only")
	}
	caller := cur.Previous().Address()
	if claimed.Has(caller.String()) {
		panic("already claimed")
	}
	if tinker.ShipCount(caller) < 1 {
		panic("no confirmed ship yet")
	}
	claimed.Set(caller.String(), runtime.ChainHeight())
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), caller, chain.Coins{{"ugnot", reward}})
	chain.Emit("BountyClaimed", "builder", caller.String())
}

// Claimed reports whether addr already claimed.
func Claimed(addr address) bool { return claimed.Has(addr.String()) }

func Render(_ string) string {
	return "# Tinker bounty\n\n1 GNOT, once, for any builder with a confirmed ship on Tinker.\n\n" +
		"Claimed so far: " + itoa(claimed.Size()) + "\n"
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	s := ""
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}
