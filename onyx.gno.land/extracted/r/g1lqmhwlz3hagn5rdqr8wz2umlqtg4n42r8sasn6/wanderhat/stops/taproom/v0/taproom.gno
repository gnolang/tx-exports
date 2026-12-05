// Package taproom is the Wanderhat checker for the "taproom" stop. It reads the app's
// own on-chain records for the signer and, if they really used the app,
// asks the Hearth to stamp their gnome. It holds no state of its own.
package taproom

import (
	"strconv"

	app "gno.land/r/g1vxsg6ht4nklaud70yaszcgkhc9ttancr9nlzzq/taproom/v2"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v0"
)

var _ = strconv.Itoa

const stopKey = "taproom"

// Visit checks your taproom record and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	who := prev.Address()
	ok, evidence := check(who)
	if !ok {
		panic("play and settle one Taproom round first")
	}
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool {
	ok, _ := check(addr)
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: taproom\n\nPlay and settle one round at [Taproom](/r/g1vxsg6ht4nklaud70yaszcgkhc9ttancr9nlzzq/taproom/v2).\n\nThen call [Visit](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/taproom/v0$help&func=Visit) from the same wallet. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v0).\n"
}

func check(who address) (bool, string) {
	lifetime, _, _, _ := app.PlayerStats(who)
	if lifetime <= 0 {
		return false, ""
	}
	return true, strconv.FormatInt(lifetime, 10) + " lifetime points"
}
