// Package coblyn is the Wanderhat checker for the "coblyn" stop. It reads
// Coblyn's own on-chain season record for the signer and, if they have joined
// a season, asks the Hearth to stamp their gnome. It holds no state.
package coblyn

import (
	"strings"

	app "gno.land/r/nym-coblyn000/coblyn/miner/v2"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const stopKey = "coblyn"

// Visit checks your Coblyn record and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	who := prev.Address()
	ok, evidence := check(who)
	if !ok {
		panic("join a Coblyn mining season first")
	}
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool {
	ok, _ := check(addr)
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: Coblyn\n\nJoin the current mining season (call Join) on [Coblyn](/r/nym-coblyn000/coblyn/miner/v2), or play at coblyn.xyz.\n\n" +
		"Then call [Visit](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/coblyn/v1$help&func=Visit) from the same wallet. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1).\n"
}

// check reads PlayerSeason, which Coblyn returns as "" for an address that
// has never joined and as a JSON object with the season number otherwise.
func check(who address) (bool, string) {
	s := app.PlayerSeason(who)
	if s == "" || !strings.HasPrefix(s, "{\"season\":") {
		return false, ""
	}
	season := strings.TrimPrefix(s, "{\"season\":")
	if i := strings.Index(season, ","); i > 0 {
		season = season[:i]
	}
	return true, "joined Coblyn mining season " + season
}
