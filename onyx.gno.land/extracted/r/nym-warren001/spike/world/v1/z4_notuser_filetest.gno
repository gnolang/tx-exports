// PKGPATH: gno.land/r/nym-warren001/spike/zplayer
package zplayer

import (
	_ "gno.land/r/nym-warren001/spike/trapdoor/v1"
	world "gno.land/r/nym-warren001/spike/world/v1"
)

// A realm (not a user) tries to drive Do.
func main(cur realm) {
	println(world.Do(cross(cur), "gno.land/r/nym-warren001/spike/trapdoor/v1", "pull"))
}

// Error:
// world: Do must be called directly by a user
