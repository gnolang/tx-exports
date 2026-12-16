// Package staketwina is a demo twin for Sightglass (staked supply, like xGNS). The realm holds 1,000,000 STK as stake and 1,000,000 xSTK were issued against it; the check compares xSTK supply with the STK the realm holds.
// SeedBug exists only to show a check turning red, and only the deployer
// can call it or Repair.
package staketwina

import "gno.land/p/nt/grc20/v0"

var (
	Stake  *grc20.Token
	XStake *grc20.Token
	stake  *grc20.PrivateLedger
	xstake *grc20.PrivateLedger
	self   address
	owner  address
)

func init(cur realm) {
	Stake, stake = grc20.NewToken("Twin Stake", "STK", 6, 0, cur)
	XStake, xstake = grc20.NewToken("Twin Staked Receipt", "xSTK", 6, 1, cur)
	self = cur.Address()
	owner = cur.Previous().Address()
	// The receipts start in the realm too, waiting for stakers to claim them.
	stake.Mint(self, 1_000_000)
	xstake.Mint(self, 1_000_000)
}

// SeedBug issues n xSTK with no stake behind them. Demo only.
func SeedBug(cur realm, n int64) {
	onlyOwner(cur)
	if err := xstake.Mint(self, n); err != nil {
		panic(err)
	}
}

// Repair burns n unbacked xSTK.
func Repair(cur realm, n int64) {
	onlyOwner(cur)
	if err := xstake.Burn(self, n); err != nil {
		panic(err)
	}
}

func onlyOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("staketwina: only the deployer can do this")
	}
}
