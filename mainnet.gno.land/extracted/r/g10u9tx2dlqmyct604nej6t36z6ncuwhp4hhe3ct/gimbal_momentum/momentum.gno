package gimbal_momentum

import (
	"gno.land/p/g10u9tx2dlqmyct604nej6t36z6ncuwhp4hhe3ct/gimbal"
	"gno.land/p/nt/ufmt/v0"
	gimbalrealm "gno.land/r/g10u9tx2dlqmyct604nej6t36z6ncuwhp4hhe3ct/gimbal"
)

// TightMomentumPolicy is a strategy written outside Gimbal: a third-party realm implements
// gimbal.RangePolicy in a few lines of Go and registers it on the Gimbal vault realm.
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
		"# dao-momentum-240: a Gimbal strategy from another realm\n\n"+
			"This realm imports `p/gimbal` and `r/gimbal`, implements `gimbal.RangePolicy` and registers it on the vault realm.\n\n"+
			"- Registered on Gimbal: `%t`\n"+
			"- This realm's `GIMBAL-T` balance: `%d`\n"+
			"- Deposit quote for 1,000,000 wugnot: swaps %d in (zeroForOne=%t), about %d GNS out\n",
		registered, shares, swapIn, dir, estOut,
	)
}
