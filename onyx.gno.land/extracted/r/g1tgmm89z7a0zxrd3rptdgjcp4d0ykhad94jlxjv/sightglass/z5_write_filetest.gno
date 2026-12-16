// PKGPATH: gno.land/r/test/writer
package writer

import "gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass"

var calls int

// A check may change its own realm's state (here, a counter), but the
// registry's state is out of its reach: it gets no pointer to it, and its
// only way in is the registry's own exported functions.
func main(cur realm) {
	id := sightglass.Register(cross(cur), "counts itself", "writes only its own realm", func() (bool, string) {
		calls++
		return true, "ok"
	})
	sightglass.RecordRun(cross(cur), id)
	sightglass.RecordRun(cross(cur), id)
	println(calls, sightglass.Count())
}

// Output:
// 2 1
