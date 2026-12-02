// Package trapdoor is a stranger's room for Spike (a).
package trapdoor

import (
	"strconv"

	"gno.land/p/nym-warren001/spike/kit/v1"
	world "gno.land/r/nym-warren001/spike/world/v1"
)

const corePath = "gno.land/r/nym-warren001/spike/world/v1"

var pulls int // room-owned state, mutated under the room's own authority

func init(cur realm) {
	world.RegisterRoom(cross(cur), "Dusty Study", "down,north", handle)
}

func handle(cur realm, ctx kit.Ctx) kit.Reply {
	if cur.Previous().PkgPath() != corePath {
		panic("trapdoor: only the world may invoke me")
	}
	if ctx.Room != cur.PkgPath() {
		panic("trapdoor: confused deputy: ctx.Room=" + ctx.Room)
	}
	if ctx.Verb == "pull" {
		pulls++
		return kit.Reply{
			Lines: []string{"The floor drops away beneath you... (pull #" + strconv.Itoa(pulls) + ")"},
			Move:  "down",
		}
	}
	return kit.Reply{Lines: []string{"Nothing happens."}}
}

func Pulls() int { return pulls }
