// Package orgen is the Wanderhat checker for the "orgen" stop. It reads
// Orgen's own on-chain record (the "hand") for the signer and, if they have
// voted on the hero's move or forged an encounter, asks the Hearth to stamp
// their gnome. It holds no state.
package orgen

import (
	"strconv"

	app "gno.land/r/g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv/orgen"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const stopKey = "orgen"

// Visit checks your Orgen hand and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	who := prev.Address()
	ok, evidence := check(who)
	if !ok {
		panic("cast one vote for the hero in Orgen first")
	}
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool {
	ok, _ := check(addr)
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: Orgen\n\nCast one vote on the hero's next move (call Vote) on [Orgen](/r/g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv/orgen).\n\n" +
		"Then call [Visit](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/orgen/v1$help&func=Visit) from the same wallet. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1).\n"
}

func check(who address) (bool, string) {
	h, ok := app.GetHand(who)
	if !ok || (h.Votes < 1 && h.Forged < 1) {
		return false, ""
	}
	return true, "cast " + strconv.Itoa(h.Votes) + " vote(s) and forged " + strconv.Itoa(h.Forged) + " encounter(s) in Orgen"
}
