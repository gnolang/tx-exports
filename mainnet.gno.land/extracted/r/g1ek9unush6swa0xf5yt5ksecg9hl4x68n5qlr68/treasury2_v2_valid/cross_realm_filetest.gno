// PKGPATH: gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/main

package main

import (
	"chain"
	"strings"
	"testing"

	rcut "gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/cutover2"
	tv1 "gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/treasury2_v1"
	tv2bad "gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/treasury2_v2_broken"
	tv2good "gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/treasury2_v2_valid"
)

func main(cur realm) {
	// Fund Blue (v1) and Valid Green (v2) realm addresses with 1000ugnot each.
	// Leave Lying Broken Green (v2-broken) at 0ugnot even though its StateDigest lies!
	v1Addr := chain.PackageAddress("gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/treasury2_v1")
	v2GoodAddr := chain.PackageAddress("gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/treasury2_v2_valid")
	testing.IssueCoins(v1Addr, chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.IssueCoins(v2GoodAddr, chain.NewCoins(chain.NewCoin("ugnot", 1000)))

	tv1.Wire(cross(cur))
	tv2bad.Wire(cross(cur))
	tv2good.Wire(cross(cur))

	println("initial:", rcut.ActiveVersion("treasury"), "addr_match:", rcut.ActiveRealmAddress("treasury") == v1Addr)

	// Write call routed through permanent router hits v1.0.0
	w1 := rcut.Exec(cross(cur), "treasury", "note", "Blue write")
	println("exec_v1:", w1)

	// Lying v2 claims identical StateDigest, but banker balance is 0ugnot vs 1000ugnot -> BLOCKED!
	resBad := rcut.Promote(cross(cur), "treasury", "v2.0.0-broken")
	println("lying_blocked:", strings.Contains(resBad, "BLOCKED"), "banker_caught:", strings.Contains(resBad, "EXACT_BANKER_BALANCE"), "active:", rcut.ActiveVersion("treasury"))

	// Live read-only check route works in gnoweb
	chk := rcut.Render("check/treasury/v2.0.0-broken")
	println("check_route_blocked:", strings.Contains(chk, "EXACT_BANKER_BALANCE"))

	// Valid v2 holds matching 1000ugnot in banker -> PASS + atomic 1-tx cutover
	resGood := rcut.Promote(cross(cur), "treasury", "v2.0.0-valid")
	println("valid_passed:", strings.Contains(resGood, "PASS"), "active:", rcut.ActiveVersion("treasury"))

	// Same permanent Exec entrypoint now routes transparently to v2.0.0-valid!
	w2 := rcut.Exec(cross(cur), "treasury", "note", "Green write")
	println("exec_v2:", w2)
	println("v2_render_has_note:", strings.Contains(rcut.Render("app/treasury"), "Green write"))
	println("v2_render_has_banker:", strings.Contains(rcut.Render("app/treasury"), "1000 ugnot"))

	// 1-tx Rollback restores v1.0.0
	rb := rcut.Rollback(cross(cur), "treasury")
	println("rolled_back:", strings.Contains(rb, "ROLLED_BACK"), "active:", rcut.ActiveVersion("treasury"))
}

// Output:
// initial: v1.0.0 addr_match: true
// exec_v1: v1.0.0 recorded note #1
// lying_blocked: true banker_caught: true active: v1.0.0
// check_route_blocked: true
// valid_passed: true active: v2.0.0-valid
// exec_v2: v2.0.0-valid recorded note #1
// v2_render_has_note: true
// v2_render_has_banker: true
// rolled_back: true active: v1.0.0
