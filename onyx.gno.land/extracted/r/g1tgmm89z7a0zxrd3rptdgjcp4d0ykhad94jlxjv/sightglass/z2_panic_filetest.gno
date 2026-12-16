// PKGPATH: gno.land/r/test/broken
package broken

import (
	"strings"

	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass"
)

// Long messages are clipped. A check that panics aborts the transaction
// that runs it: Gno never lets a panic cross a realm boundary, so the
// registry can't catch it, and nothing about that run is stored.
func main(cur realm) {
	long := sightglass.Register(cross(cur), "long message", "messages are clipped", func() (bool, string) {
		return true, strings.Repeat("x", 1000)
	})
	println(len(sightglass.Preview(long)) < 300)
	id := sightglass.Register(cross(cur), "panics", "a check that panics", func() (bool, string) {
		panic("boom")
	})
	sightglass.RecordRun(cross(cur), id)
}

// Output:
// true

// Error:
// boom
