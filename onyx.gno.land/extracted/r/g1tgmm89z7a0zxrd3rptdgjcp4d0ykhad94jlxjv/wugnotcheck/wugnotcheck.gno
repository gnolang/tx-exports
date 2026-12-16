// Package wugnotcheck registers one check: wrapped GNOT is fully backed.
package wugnotcheck

import (
	"chain"
	"chain/banker"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/gnoland/wugnot"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/canary"
)

var ID int

func init(cur realm) {
	ID = canary.Register(cross(cur), "wugnot is fully backed",
		"Total wugnot supply never exceeds the ugnot held by the wugnot realm.",
		func() (bool, string) {
			supply := wugnot.TotalSupply()
			held := banker.NewReadonlyBanker().GetCoins(chain.PackageAddress("gno.land/r/gnoland/wugnot")).AmountOf("ugnot")
			return held >= supply, ufmt.Sprintf("supply %d, held %d ugnot", supply, held)
		})
}
