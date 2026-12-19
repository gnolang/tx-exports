// Package gnomestop is the Wanderhat checker for the "day100" stop. It reads
// Day 100's own on-chain badges for the signer and, if they have claimed one,
// asks the Hearth to stamp their gnome. It holds no state.
package gnomestop

import (
	"strconv"

	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
	"gno.land/r/nym-finney001/day100"
)

const stopKey = "day100"

// Visit checks your Day 100 badge and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	ok, evidence := check(prev.Address())
	if !ok {
		panic("claim your Day 100 badge first: first100days.vercel.app")
	}
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool {
	ok, _ := check(addr)
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: Day 100\n\nClaim your free badge on [Day 100](/r/nym-finney001/day100) " +
		"or at [first100days.vercel.app](https://first100days.vercel.app).\n\n" +
		"Then call [Visit](/r/nym-finney001/gnomestop/v1$help&func=Visit) from the same wallet. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1).\n"
}

// check passes anyone who holds a badge; the evidence says if it is a Founding one.
func check(who address) (bool, string) {
	serial, _, ok := day100.BadgeOf(who)
	if !ok {
		return false, ""
	}
	if day100.IsFounding(who) {
		return true, "holds Founding badge #" + strconv.Itoa(serial) + " on Day 100"
	}
	return true, "holds badge #" + strconv.Itoa(serial) + " on Day 100"
}
