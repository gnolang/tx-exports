// PKGPATH: gno.land/r/signpost/filetests/z_1_tip_from_realm_filetest

package z_1_tip_from_realm_filetest

import (
	"chain"
	"testing"

	"gno.land/r/g1fvkz2u3a3w7cfj24sn5rcz5nqd8gjdlfdu2z33/signpost/v1"
)

// A realm (here, this filetest) tries to tip with coins the wallet
// attached to the transaction. OriginSend cannot be trusted outside a
// direct wallet call, so Tip refuses and the whole transaction reverts.
func main(cur realm) {
	ada := chain.PackageAddress("tipattack/ada")
	testing.SetRealm(testing.NewUserRealm(ada))
	signpost.Register(cross(cur), "ada", "Ada")

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/signpost/filetests/z_1_tip_from_realm_filetest"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5000000)))
	signpost.Tip(cross(cur), "ada", "not my coins")
}

// Error:
// tips must be sent directly from a wallet
