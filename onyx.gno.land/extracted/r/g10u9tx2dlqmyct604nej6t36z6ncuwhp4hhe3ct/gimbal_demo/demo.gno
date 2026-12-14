package gimbal_demo

import (
	"gno.land/p/g10u9tx2dlqmyct604nej6t36z6ncuwhp4hhe3ct/gimbal"
	"gno.land/p/nt/ufmt/v0"
	gimbalrealm "gno.land/r/g10u9tx2dlqmyct604nej6t36z6ncuwhp4hhe3ct/gimbal"
)

// TightMomentumPolicy demonstrates a third-party realm implementing gimbal.RangePolicy
// in 15 lines of readable Go and registering it on the live Gimbal vault realm.
type TightMomentumPolicy struct{}

func (TightMomentumPolicy) Name() string        { return "dao-momentum-240" }
func (TightMomentumPolicy) Description() string { return "Example strategy from another realm: ±240 ticks, 65% on the side the price is moving." }
func (TightMomentumPolicy) ComputeRange(spot, twap, spacing, lo, hi int32) (int32, int32, bool) {
	return gimbal.AsymmetricTrendPolicy{HalfWidthTicks: 240, SkewBps: 6500, TriggerPct: 55}.
		ComputeRange(spot, twap, spacing, lo, hi)
}

var (
	registered bool
	realmAddr  address
)

func init(cur realm) {
	realmAddr = cur.Address()
}

// RegisterDaoPolicy registers TightMomentumPolicy on Gimbal so vaults can adopt it.
func RegisterDaoPolicy(cur realm) {
	if registered {
		return
	}
	gimbalrealm.RegisterPolicy(cross(cur), TightMomentumPolicy{})
	registered = true
}

func Render(_ string) string {
	shares := gimbalrealm.BalanceOf(realmAddr)
	dir, swapIn, estOut := gimbalrealm.PreviewDeposit(0, 1000000, 0)
	return ufmt.Sprintf(
		"# Gimbal Composable Importer Demo\n\n"+
			"Demonstrates third-party Gno composability importing both `p/gimbal` and `r/gimbal`.\n\n"+
			"- Policy registered: `%t` (`dao-momentum-240`)\n"+
			"- DAO Treasury `GIMBAL-T` (`GRC20`) Balance: `%d`\n"+
			"- Live Zap Quote for 1,000,000 wugnot -> swapIn=%d (zeroForOne=%t, estOut=%d GNS)\n",
		registered, shares, swapIn, dir, estOut,
	)
}
