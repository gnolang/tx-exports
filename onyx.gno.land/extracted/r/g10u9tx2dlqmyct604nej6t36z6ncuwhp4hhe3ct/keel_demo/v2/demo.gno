package keel_demo

import (
	"gno.land/p/g10u9tx2dlqmyct604nej6t36z6ncuwhp4hhe3ct/keel"
	"gno.land/p/nt/ufmt/v0"
	keelrealm "gno.land/r/g10u9tx2dlqmyct604nej6t36z6ncuwhp4hhe3ct/keel/v2"
)

// TightMomentumPolicy demonstrates a third-party realm implementing keel.RangePolicy
// in 15 lines of readable Go and registering it on the live Keel vault realm.
type TightMomentumPolicy struct{}

func (TightMomentumPolicy) Name() string        { return "dao-momentum-240" }
func (TightMomentumPolicy) Description() string { return "Example DAO policy: 240-tick band skewed 65/35 with spot vs TWAP." }
func (TightMomentumPolicy) ComputeRange(spot, twap, spacing, lo, hi int32) (int32, int32, bool) {
	return keel.AsymmetricTrendPolicy{HalfWidthTicks: 240, SkewBps: 6500, TriggerPct: 55}.
		ComputeRange(spot, twap, spacing, lo, hi)
}

var (
	registered bool
	realmAddr  address
)

func init(cur realm) {
	realmAddr = cur.Address()
}

// RegisterDaoPolicy registers TightMomentumPolicy on Keel so vaults can adopt it.
func RegisterDaoPolicy(cur realm) {
	if registered {
		return
	}
	keelrealm.RegisterPolicy(cross(cur), TightMomentumPolicy{})
	registered = true
}

func Render(_ string) string {
	shares := keelrealm.BalanceOf(realmAddr)
	dir, swapIn, estOut := keelrealm.PreviewDeposit(0, 1000000, 0)
	return ufmt.Sprintf(
		"# Keel Composable Importer Demo\n\n"+
			"Demonstrates third-party Gno composability importing both `p/keel` and `r/keel`.\n\n"+
			"- Policy registered: `%t` (`dao-momentum-240`)\n"+
			"- DAO Treasury `KEEL-T` (`GRC20`) Balance: `%d`\n"+
			"- Live Zap Quote for 1,000,000 wugnot -> swapIn=%d (zeroForOne=%t, estOut=%d GNS)\n",
		registered, shares, swapIn, dir, estOut,
	)
}
