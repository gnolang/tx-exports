// PKGPATH: gno.land/r/test/z3
// Digging must touch an existing room and land on an empty cell.
package z3

import (
	"gno.land/r/test/uc/foundry"
)

func main(cur realm) {
	foundry.Plant(cross(cur), 3, 3)
}

// Error:
// undercroft: (3,3) must touch an existing room
