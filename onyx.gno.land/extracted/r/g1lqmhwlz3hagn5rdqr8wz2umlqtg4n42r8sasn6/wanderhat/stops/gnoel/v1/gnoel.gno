// Package gnoel is the Wanderhat checker for the "gnoel" stop. It reads the app's
// own on-chain records for the signer and, if they really used the app,
// asks the Hearth to stamp their gnome. It holds no state of its own.
package gnoel

import (
	"strconv"

	app "gno.land/r/g1f4k94fjje9tpeekkrnyv2qc7stwxdqp9vcfjg8/advent/v1"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const stopKey = "gnoel"

// Visit checks your Gnoël advent record and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	who := prev.Address()
	ok, evidence := check(who)
	if !ok {
		panic("send a guess on the Gnoël advent calendar first")
	}
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool {
	ok, _ := check(addr)
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: Gnoël advent\n\nOpen a door on the Gnoël advent calendar and send a sealed guess on [Gnoël advent](/r/g1f4k94fjje9tpeekkrnyv2qc7stwxdqp9vcfjg8/advent/v1).\n\n" +
		"Then call [Visit](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/gnoel/v1$help&func=Visit) from the same wallet. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1).\n"
}

func check(who address) (bool, string) {
	p := app.Progress(who.String())
	tried, solved := 0, 0
	for i := 0; i < len(p); i++ {
		if p[i] != '0' {
			tried++
		}
		if p[i] == '3' {
			solved++
		}
	}
	if tried == 0 {
		return false, ""
	}
	return true, strconv.Itoa(tried) + " doors tried, " + strconv.Itoa(solved) + " solved"
}
