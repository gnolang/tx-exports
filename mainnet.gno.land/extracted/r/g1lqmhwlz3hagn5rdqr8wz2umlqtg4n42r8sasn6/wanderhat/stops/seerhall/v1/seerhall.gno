// Package seerhall is the Wanderhat checker for the "seerhall" stop. It reads
// Seerhall's own on-chain record for the signer and, if they have made at
// least one forecast, asks the Hearth to stamp their gnome. It holds no state.
package seerhall

import (
	"strconv"
	"strings"

	app "gno.land/r/g10y4q0lhfkynwmnsg5vwme0558l38ez94t39epw/seerhall/hall"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const stopKey = "seerhall"

// Visit checks your Seerhall record and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	who := prev.Address()
	ok, evidence := check(who)
	if !ok {
		panic("make one forecast in Seerhall first")
	}
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool {
	ok, _ := check(addr)
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: Seerhall\n\nForecast one open question (call Forecast) on [Seerhall](/r/g10y4q0lhfkynwmnsg5vwme0558l38ez94t39epw/seerhall/hall).\n\n" +
		"Then call [Visit](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/seerhall/v1$help&func=Visit) from the same wallet. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1).\n"
}

// check reads the forecasts field of PlayerInfo:
// rating|level|title|honor|forecasts|scored.
func check(who address) (bool, string) {
	parts := strings.Split(app.PlayerInfo(who), "|")
	if len(parts) != 6 {
		return false, ""
	}
	n, err := strconv.Atoi(parts[4])
	if err != nil || n < 1 {
		return false, ""
	}
	return true, "forecast " + strconv.Itoa(n) + " Seerhall question(s)"
}
