// PKGPATH: gno.land/r/test/z4
package z4

import (
	"gno.land/r/test/uc/door"
	"gno.land/r/test/uc/foundry"
)

func main(cur realm) {
	foundry.Plant(cross(cur), 1, 0)
	door.Plant(cross(cur), 1, 0)
}

// Error:
// undercroft: (1,0) is already dug
