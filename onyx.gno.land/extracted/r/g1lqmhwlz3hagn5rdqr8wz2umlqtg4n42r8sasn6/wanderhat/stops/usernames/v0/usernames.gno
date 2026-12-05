// Package usernames is the Wanderhat checker for the "usernames" stop. It reads the app's
// own on-chain records for the signer and, if they really used the app,
// asks the Hearth to stamp their gnome. It holds no state of its own.
package usernames

import (
	"strconv"

	app "gno.land/r/sys/users"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v0"
)

var _ = strconv.Itoa

const stopKey = "usernames"

// Visit checks your usernames record and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	who := prev.Address()
	ok, evidence := check(who)
	if !ok {
		panic("register a gno.land username first (gno.land/r/sys/users)")
	}
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool {
	ok, _ := check(addr)
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: usernames\n\nRegister a username at [gno.land/r/sys/users](/r/sys/users).\n\nThen call [Visit](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/usernames/v0$help&func=Visit) from the same wallet. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v0).\n"
}

func check(who address) (bool, string) {
	u := app.ResolveAddress(who)
	if u == nil {
		return false, ""
	}
	return true, "username @" + u.Name()
}
