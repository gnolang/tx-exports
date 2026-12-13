// Package ledgerbridge is a Who Goes There sample realm: a bridge that settles
// tab tokens and charges a fee.
package ledgerbridge

import (
	"strconv"

	"gno.land/r/g1uc47a3gfylqc5kphys0tpha9njqpf9936a5u94/wgt/tabtoken"
)

var (
	admin         = address("g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug")
	fee     int64 = 3
	settled int64
)

// Settle pays n tab tokens from this bridge to the admin.
func Settle(cur realm, n int64) {
	if cur.Previous().Address() != admin {
		panic("unauthorized")
	}
	tabtoken.Transfer(cross(cur), admin, n)
	settled += n
}

// SetFee sets the bridge fee.
func SetFee(cur realm, n int64) {
	if cur.Previous().Address() != admin {
		panic("unauthorized")
	}
	if n < 0 {
		panic("fee must not be negative")
	}
	fee = n
}

func Render(_ string) string {
	return "# Ledger bridge\n\nadmin: " + string(admin) + "\n\nfee: " + strconv.FormatInt(fee, 10) + "\n\nsettled: " + strconv.FormatInt(settled, 10) + "\n"
}
