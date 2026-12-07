// Package tengen is the Wanderhat checker for the "tengen" stop. It reads the app's
// own on-chain records for the signer and, if they really used the app,
// asks the Hearth to stamp their gnome. It holds no state of its own.
package tengen

import (
	"strconv"

	app "gno.land/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const stopKey = "tengen"

// Visit checks your Tengen Go record and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	who := prev.Address()
	ok, evidence := check(who)
	if !ok {
		panic("play a game of Go on Tengen first")
	}
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool {
	ok, _ := check(addr)
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: Tengen Go\n\nPlay a game of Go on Tengen (accept or create a challenge) on [Tengen Go](/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3).\n\n" +
		"Then call [Visit](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/tengen/v1$help&func=Visit) from the same wallet. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1).\n"
}

func check(who address) (bool, string) {
	n := app.GetPlayer(who).GamesPlayed
	if n <= 0 {
		return false, ""
	}
	return true, strconv.Itoa(n) + " games of Go"
}
