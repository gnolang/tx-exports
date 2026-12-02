// PKGPATH: gno.land/r/nym-warren001/spike/zplayer
package zplayer

import (
	"testing"

	trapdoor "gno.land/r/nym-warren001/spike/trapdoor/v1"
	world "gno.land/r/nym-warren001/spike/world/v1"
)

const alice = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(alice))
	println(world.Do(cross(cur), "gno.land/r/nym-warren001/spike/trapdoor/v1", "pull"))
	println(world.Do(cross(cur), "gno.land/r/nym-warren001/spike/trapdoor/v1", "pull"))
	println("pulls:", trapdoor.Pulls(), "calls:", world.Calls())
}

// Output:
// The floor drops away beneath you... (pull #1)
// The floor drops away beneath you... (pull #2)
// pulls: 2 calls: 2
