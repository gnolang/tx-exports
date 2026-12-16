// Package pools reports GnoSwap facts to Kini, read directly on chain. Anyone
// may call Refresh or Report. It is separate from sources so that trouble in
// GnoSwap cannot stop the other facts.
package pools

import (
	"strconv"

	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/router"
	"gno.land/r/gnoswap/staker"
	"gno.land/r/nym-kiniapp001/kini/v3"
)

// gnotGns is the GNOT/GNS pool with a 0.3% swap fee.
const gnotGns = "gno.land/r/gnoland/wugnot.wugnot:gno.land/r/gnoswap/gns.GNS:3000"

var names = []string{"gnot-in-gns-pool", "gns-per-gnot", "withdrawal-fee-bps", "creation-fee-gns", "router-fee-bps", "unstaking-fee-bps", "pool-code"}

// Refresh reports every fact.
func Refresh(cur realm) {
	for _, name := range names {
		kini.Record(cross(cur), name, read(name))
	}
}

// Report reports one fact. It needs far less gas than Refresh.
func Report(cur realm, name string) { kini.Record(cross(cur), name, read(name)) }

// read panics if the pool is gone, so the old report goes stale instead of being
// replaced by a made-up zero.
func read(name string) string {
	switch name {
	case "gnot-in-gns-pool":
		balance, err := pool.GetBalanceToken0(gnotGns)
		if err != nil {
			panic(err)
		}
		return strconv.FormatInt(balance/1000000, 10)
	case "gns-per-gnot":
		tick, err := pool.GetSlot0Tick(gnotGns)
		if err != nil {
			panic(err)
		}
		return price(tick)
	case "withdrawal-fee-bps":
		return strconv.FormatUint(pool.GetWithdrawalFee(), 10)
	case "creation-fee-gns":
		return strconv.FormatInt(pool.GetPoolCreationFee()/1000000, 10)
	case "router-fee-bps":
		return strconv.FormatUint(router.GetSwapFee(), 10)
	case "unstaking-fee-bps":
		return strconv.FormatUint(staker.GetUnstakingFee(), 10)
	case "pool-code":
		return pool.GetImplementationPackagePath()
	}
	panic("no such fact: " + name)
}

// price is 1.0001^tick with two decimals: how GnoSwap stores a price. Both
// tokens have six decimals, so no scaling is needed.
func price(tick int32) string {
	out, base, n := 1.0, 1.0001, tick
	if n < 0 {
		base, n = 1/base, -n
	}
	for ; n > 0; n /= 2 {
		if n%2 == 1 {
			out *= base
		}
		base *= base
	}
	return strconv.FormatFloat(out, 'f', 2, 64)
}

// Render shows what Refresh would report right now.
func Render(_ string) string {
	about := []string{
		"Whole GNOT held by the GNOT/GNS 0.3% pool",
		"Price in that pool at this moment. One large swap can move it, so do not build on it alone",
		"Share of collected swap fees that GnoSwap keeps; 100 is 1%",
		"Price of a new pool, in GNS",
		"Fee for a swap through the router; 15 is 0.15%",
		"Share of staking rewards that GnoSwap keeps",
		"The code that runs the pools now. GnoSwap can replace it",
	}
	out := "# GnoSwap facts for Kini\n\nRead live from [GnoSwap](/r/gnoswap/pool):\n\n| Fact | Value now | Meaning |\n|---|---|---|\n"
	for i, name := range names {
		out += "| " + name + " | " + read(name) + " | " + about[i] + " |\n"
	}
	return out + "\n<gno-button href=\"/r/nym-kiniapp001/pools/v3$help&func=Refresh\" label=\"Report these to Kini\" />\n"
}
