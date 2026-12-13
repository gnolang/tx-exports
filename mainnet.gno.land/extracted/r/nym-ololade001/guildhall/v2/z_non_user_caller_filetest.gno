// PKGPATH: gno.land/r/nym-ololade001/guildhall/v2/filetests/z_non_user_caller_filetest

package z_non_user_caller_filetest

import (
	"chain"

	"gno.land/r/nym-ololade001/guildhall/v2"
)

func ugnot(amt int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin("ugnot", amt))
}

// A realm calling PostSlots is not a user call: the OriginSend envelope is
// only meaningful for a pure EOA caller, so the realm must reject it before
// looking at the coins.
func main(cur realm) {
	guildhall.PostSlots(cross(cur), "sneaky", "realm caller", 1, 600, 1200, 20000)
}

// Error:
// PostSlots must be called directly by a user (maketx call)
