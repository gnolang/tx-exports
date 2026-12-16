// PKGPATH: gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/main

package main

import (
	"strings"

	rcut "gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/cutover"
	tv1 "gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/treasury_v1"
	tv2bad "gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/treasury_v2_broken"
	tv2good "gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/treasury_v2_valid"
)

func main(cur realm) {
	tv1.Wire(cross(cur))
	tv2bad.Wire(cross(cur))
	tv2good.Wire(cross(cur))

	println("initial:", rcut.ActiveVersion("treasury"))

	resBad := rcut.Promote(cross(cur), "treasury", "v2.0.0-broken")
	println("broken_blocked:", strings.Contains(resBad, "BLOCKED"), "active:", rcut.ActiveVersion("treasury"))

	resGood := rcut.Promote(cross(cur), "treasury", "v2.0.0-valid")
	println("valid_passed:", strings.Contains(resGood, "PASS"), "active:", rcut.ActiveVersion("treasury"))
	println("stats_live:", strings.Contains(rcut.Render("app/treasury/stats"), "Zero-downtime cutover verified"))

	rb := rcut.Rollback(cross(cur), "treasury")
	println("rolled_back:", strings.Contains(rb, "ROLLED_BACK"), "active:", rcut.ActiveVersion("treasury"))
}

// Output:
// initial: v1.0.0
// broken_blocked: true active: v1.0.0
// valid_passed: true active: v2.0.0-valid
// stats_live: true
// rolled_back: true active: v1.0.0
