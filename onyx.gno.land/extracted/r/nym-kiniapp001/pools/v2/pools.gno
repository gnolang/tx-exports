// Package pools reports GnoSwap facts to Kini, read directly on chain. Anyone
// may call Refresh. It is separate from sources so that trouble in GnoSwap
// cannot stop the other facts.
package pools

import (
	"strconv"

	"gno.land/r/gnoswap/pool"
	"gno.land/r/nym-kiniapp001/kini/v2"
)

// gnotGns is the GNOT/GNS pool with a 0.3% swap fee.
const gnotGns = "gno.land/r/gnoland/wugnot.wugnot:gno.land/r/gnoswap/gns.GNS:3000"

// Refresh reads GnoSwap and reports the values to Kini.
func Refresh(cur realm) {
	kini.Record(cross(cur), "gnot-in-gns-pool", gnotInPool())
	kini.Record(cross(cur), "withdrawal-fee-bps", withdrawalFee())
	kini.Record(cross(cur), "creation-fee-gns", creationFee())
	kini.Record(cross(cur), "pool-code", pool.GetImplementationPackagePath())
}

// gnotInPool is in whole GNOT. It panics if the pool is gone, so the old report
// goes stale instead of being replaced by a made-up zero.
func gnotInPool() string {
	balance, err := pool.GetBalanceToken0(gnotGns)
	if err != nil {
		panic(err)
	}
	return strconv.FormatInt(balance/1000000, 10)
}

// withdrawalFee is what GnoSwap keeps of collected swap fees, in hundredths of a percent.
func withdrawalFee() string { return strconv.FormatUint(pool.GetWithdrawalFee(), 10) }

// creationFee is the price of a new pool in whole GNS.
func creationFee() string { return strconv.FormatInt(pool.GetPoolCreationFee()/1000000, 10) }

// Render shows what Refresh would report right now.
func Render(_ string) string {
	return "# GnoSwap facts for Kini\n\nRead live from the [GnoSwap pool realm](/r/gnoswap/pool):\n\n" +
		"| Fact | Value now | Meaning |\n|---|---|---|\n" +
		"| gnot-in-gns-pool | " + gnotInPool() + " | Whole GNOT held by the GNOT/GNS 0.3% pool |\n" +
		"| withdrawal-fee-bps | " + withdrawalFee() + " | Share of collected swap fees that GnoSwap keeps; 100 is 1% |\n" +
		"| creation-fee-gns | " + creationFee() + " | Price of a new pool, in GNS |\n" +
		"| pool-code | " + pool.GetImplementationPackagePath() + " | The code that runs the pools now. GnoSwap can replace it |\n\n" +
		"<gno-button href=\"/r/nym-kiniapp001/pools/v2$help&func=Refresh\" label=\"Report these to Kini\" />\n"
}
