// PKGPATH: gno.land/r/test/crash
package crash

import (
	"strings"

	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass"
)

// A check that writes a nil map crashes the VM; recover can't catch it.
// The run's transaction aborts, so nothing is stored, and the list page,
// which never runs checks, still renders.
func main(cur realm) {
	var m map[string]int
	id := sightglass.Register(cross(cur), "crashes", "writes a nil map", func() (bool, string) {
		m["x"] = 1
		return true, ""
	})
	println(strings.Contains(sightglass.Render(""), "not recorded yet"))
	sightglass.RecordRun(cross(cur), id)
}

// Output:
// true

// Error:
// runtime error: uninitialized map index
