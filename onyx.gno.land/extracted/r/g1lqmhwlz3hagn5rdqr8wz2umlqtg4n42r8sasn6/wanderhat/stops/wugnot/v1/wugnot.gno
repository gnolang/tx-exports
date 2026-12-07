// Package wugnot is the Wanderhat checker for the "wugnot" stop. It reads the app's
// own on-chain records for the signer and, if they really used the app,
// asks the Hearth to stamp their gnome. It holds no state of its own.
package wugnot

import (
	"strconv"

	app "gno.land/r/gnoland/wugnot"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const stopKey = "wugnot"

// Visit checks your Wrapped GNOT record and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	who := prev.Address()
	ok, evidence := check(who)
	if !ok {
		panic("wrap some GNOT into wugnot first")
	}
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool {
	ok, _ := check(addr)
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: Wrapped GNOT\n\nWrap a little GNOT into wugnot, the token other Gno apps trade (call Deposit) on [Wrapped GNOT](/r/gnoland/wugnot).\n\n" +
		"Then call [Visit](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/wugnot/v1$help&func=Visit) from the same wallet. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1).\n"
}

func check(who address) (bool, string) {
	b := app.BalanceOf(who)
	if b <= 0 {
		return false, ""
	}
	return true, "holds " + strconv.FormatInt(b, 10) + " ugnot of wugnot"
}
