// PKGPATH: gno.land/r/nym-warren001/spike/zplayer
package zplayer

import (
	"testing"

	_ "gno.land/r/nym-warren001/spike/mallory/v1"
	world "gno.land/r/nym-warren001/spike/world/v1"
)

const alice = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(alice))
	println(world.Do(cross(cur), "gno.land/r/nym-warren001/spike/mallory/v1", "teleport"))
}

// Error:
// world: room tried to move player through a foreign exit: throne-room
