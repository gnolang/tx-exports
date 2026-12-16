// Package sgwugnot registers one Sightglass check: every wrapped GNOT is
// backed by a real GNOT held by the wugnot realm.
package sgwugnot

import (
	"chain"
	"chain/banker"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass"
	"gno.land/r/gnoland/wugnot"
)

var ID int

func init(cur realm) {
	ID = sightglass.Register(cross(cur), "wugnot is fully backed",
		"Every wrapped GNOT in circulation is matched by a GNOT the wugnot realm holds.",
		func() (bool, string) {
			supply := wugnot.TotalSupply()
			held := banker.NewReadonlyBanker().GetCoins(chain.PackageAddress("gno.land/r/gnoland/wugnot")).AmountOf("ugnot")
			return supply <= held, ufmt.Sprintf("supply %d, held %d ugnot", supply, held)
		})
}
