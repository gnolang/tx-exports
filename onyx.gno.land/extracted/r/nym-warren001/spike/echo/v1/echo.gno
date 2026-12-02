// Package echo is a Spike (b) room: it reports who the world says is acting
// and whether the tx was signed by a session key.
package echo

import (
	"chain/runtime"
	"strconv"

	"gno.land/p/nym-warren001/spike/kit/v1"
	world "gno.land/r/nym-warren001/spike/world/v1"
)

func init(cur realm) {
	world.RegisterRoom(cross(cur), "Echo Chamber", "", handle)
}

func handle(cur realm, ctx kit.Ctx) kit.Reply {
	if cur.Previous().PkgPath() != "gno.land/r/nym-warren001/spike/world/v1" {
		panic("echo: only the world may invoke me")
	}
	keyAddr, expires, paths, isSession := runtime.GetSessionInfo()
	lines := []string{
		"actor=" + ctx.Actor,
		"session=" + strconv.FormatBool(isSession),
	}
	if isSession {
		lines = append(lines, "sessionKey="+keyAddr.String(), "expires="+strconv.FormatInt(expires, 10))
		for _, p := range paths {
			lines = append(lines, "allow="+p)
		}
	}
	return kit.Reply{Lines: lines}
}
