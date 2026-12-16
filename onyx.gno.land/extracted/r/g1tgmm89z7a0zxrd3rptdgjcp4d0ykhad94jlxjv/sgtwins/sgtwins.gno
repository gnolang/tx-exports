// Package sgtwins registers two Sightglass checks over the demo pools:
// the books never claim more than the pool holds.
package sgtwins

import (
	"chain"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/pooltwina"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/pooltwinb"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass"
)

var A, B int

func init(cur realm) {
	A = sightglass.Register(cross(cur), "demo pool A: books match holdings",
		"Demo pool A (never seeded) records no more TWIN than it holds.",
		func() (bool, string) {
			r, h := pooltwina.Reserve(), pooltwina.Token.BalanceOf(chain.PackageAddress("gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/pooltwina"))
			return r <= h, ufmt.Sprintf("recorded %d, holds %d TWIN", r, h)
		})
	B = sightglass.Register(cross(cur), "demo pool B: books match holdings",
		"Demo pool B (a bug can be seeded on purpose) records no more TWIN than it holds.",
		func() (bool, string) {
			r, h := pooltwinb.Reserve(), pooltwinb.Token.BalanceOf(chain.PackageAddress("gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/pooltwinb"))
			return r <= h, ufmt.Sprintf("recorded %d, holds %d TWIN", r, h)
		})
}
