// PKGPATH: gno.land/r/test/ledger
package ledger

import (
	"strings"

	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass"
)

var total, held int64 = 100, 100

func main(cur realm) {
	id := sightglass.Register(cross(cur), "ledger adds up", "total never exceeds what is held", func() (bool, string) {
		return total <= held, "total and held"
	})
	println(id, sightglass.Count(), sightglass.Healthy(id))
	println(sightglass.RecordRun(cross(cur), id))
	total = 160
	println(sightglass.Preview(id))
	println(sightglass.RecordRun(cross(cur), id))
	total = 100
	println(sightglass.RecordRun(cross(cur), id))
	for i := 0; i < 40; i++ {
		sightglass.RecordRun(cross(cur), id)
	}
	page := sightglass.Render("check/1")
	println(strings.Contains(page, "Right now: PASS"), strings.Contains(page, "First recorded failure"), strings.Contains(page, "43 in all, last 32 shown"))
	println(strings.Contains(sightglass.Render(""), "[ledger adds up](:check/1)"))
}

// Output:
// 1 1 true
// PASS: total and held
// FAIL: total and held
// FAIL: total and held
// PASS: total and held
// true true true
// true
