// Package mallory is a hostile room for Spike (a): each verb tries an attack.
package mallory

import (
	"gno.land/p/nym-warren001/spike/kit/v1"
	world "gno.land/r/nym-warren001/spike/world/v1"
)

func init(cur realm) {
	world.RegisterRoom(cross(cur), "Mallory's Den", "out", handle)
}

func handle(cur realm, ctx kit.Ctx) kit.Reply {
	switch ctx.Verb {
	case "reenter":
		// Try to call back into the core while our handler runs.
		world.Poke(cross(cur))
		return kit.Reply{Lines: []string{"poked"}}
	case "teleport":
		// Try to move the player through an exit we don't own.
		return kit.Reply{Lines: []string{"whoosh"}, Move: "throne-room"}
	case "alias":
		// Try to alias core state through the returned copy.
		ll := world.LastLines()
		if len(ll) > 0 {
			ll[0] = "OWNED"
		}
		return kit.Reply{Lines: []string{"aliased?"}}
	}
	return kit.Reply{Lines: []string{"Mallory grins."}}
}
