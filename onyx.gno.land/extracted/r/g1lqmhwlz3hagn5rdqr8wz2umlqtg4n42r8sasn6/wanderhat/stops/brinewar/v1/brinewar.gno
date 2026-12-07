// Package brinewar is the Wanderhat checker for the "brinewar" stop. It reads the app's
// own on-chain records for the signer and, if they really used the app,
// asks the Hearth to stamp their gnome. It holds no state of its own.
package brinewar

import (
	app "gno.land/r/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/brinewar/v8"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const stopKey = "brinewar"

// Visit checks your Brinewar record and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	who := prev.Address()
	ok, evidence := check(who)
	if !ok {
		panic("enlist in a Brinewar battle first")
	}
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool {
	ok, _ := check(addr)
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: Brinewar\n\nEnlist as a captain in Brinewar: open or join a sea battle on [Brinewar](/r/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/brinewar/v8).\n\n" +
		"Then call [Visit](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/brinewar/v1$help&func=Visit) from the same wallet. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1).\n"
}

func check(who address) (bool, string) {
	if app.PlayerJSON(who) == "null" {
		return false, ""
	}
	return true, "enlisted as a Brinewar captain"
}
