// PKGPATH: gno.land/r/test
package test

import (
	"gno.land/r/g1x65zaklt0cw4peqak855d2hrhql9n4lf9zy3vk/taverndice3"
)

func main(cur realm) {
	// An unknown duel id must panic like the other getters.
	_ = taverndice3.DuelResult(999999)
}

// Error:
// no such duel
