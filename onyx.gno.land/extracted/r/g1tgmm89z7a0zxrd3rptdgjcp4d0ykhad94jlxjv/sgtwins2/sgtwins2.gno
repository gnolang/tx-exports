// Package sgtwins2 registers Sightglass checks over four more pairs of demo
// twins, one pair per pattern the mainnet checks watch: a wrapped coin,
// staked supply, a lock counter and launchpad deposits. Twin A is never
// seeded; twin B gets a bug seeded on purpose.
package sgtwins2

import (
	"chain"
	"chain/banker"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/wraptwina"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/wraptwinb"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/staketwina"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/staketwinb"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/locktwina"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/locktwinb"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/launchtwina"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/launchtwinb"
)

const ns = "gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/"

var WrapA, StakeA, LockA, LaunchA, WrapB, StakeB, LockB, LaunchB int

func ugnot(pkg string) int64 {
	return banker.NewReadonlyBanker().GetCoins(chain.PackageAddress(ns + pkg)).AmountOf("ugnot")
}

func init(cur realm) {
	WrapA = sightglass.Register(cross(cur), "demo wrapped coin A: every WTG is backed",
		"Demo wrapped coin A (never seeded): WTG supply never exceeds the GNOT the realm holds.",
		func() (bool, string) {
			supply, held := wraptwina.Token.TotalSupply(), ugnot("wraptwina")
			return supply <= held, ufmt.Sprintf("supply %d WTG, holds %d ugnot", supply, held)
		})
	StakeA = sightglass.Register(cross(cur), "demo staking A: every xSTK is staked",
		"Demo staking realm A (never seeded): xSTK supply never exceeds the STK the realm holds.",
		func() (bool, string) {
			supply, held := staketwina.XStake.TotalSupply(), staketwina.Stake.BalanceOf(chain.PackageAddress(ns+"staketwina"))
			return supply <= held, ufmt.Sprintf("xSTK supply %d, holds %d STK", supply, held)
		})
	LockA = sightglass.Register(cross(cur), "demo lock A: locked total is held",
		"Demo lock A (never seeded): the recorded locked total never exceeds the GNOT the realm holds.",
		func() (bool, string) {
			locked, held := locktwina.Locked(), ugnot("locktwina")
			return locked <= held, ufmt.Sprintf("records %d locked, holds %d ugnot", locked, held)
		})
	LaunchA = sightglass.Register(cross(cur), "demo launchpad A: deposits are held",
		"Demo launchpad A (never seeded): the projects' recorded deposits never add up to more LCH than the realm holds.",
		func() (bool, string) {
			dep, held := launchtwina.Deposited(), launchtwina.Token.BalanceOf(chain.PackageAddress(ns+"launchtwina"))
			return dep <= held, ufmt.Sprintf("records %d deposited, holds %d LCH", dep, held)
		})
	WrapB = sightglass.Register(cross(cur), "demo wrapped coin B: every WTG is backed",
		"Demo wrapped coin B (a bug can be seeded on purpose): WTG supply never exceeds the GNOT the realm holds.",
		func() (bool, string) {
			supply, held := wraptwinb.Token.TotalSupply(), ugnot("wraptwinb")
			return supply <= held, ufmt.Sprintf("supply %d WTG, holds %d ugnot", supply, held)
		})
	StakeB = sightglass.Register(cross(cur), "demo staking B: every xSTK is staked",
		"Demo staking realm B (a bug can be seeded on purpose): xSTK supply never exceeds the STK the realm holds.",
		func() (bool, string) {
			supply, held := staketwinb.XStake.TotalSupply(), staketwinb.Stake.BalanceOf(chain.PackageAddress(ns+"staketwinb"))
			return supply <= held, ufmt.Sprintf("xSTK supply %d, holds %d STK", supply, held)
		})
	LockB = sightglass.Register(cross(cur), "demo lock B: locked total is held",
		"Demo lock B (a bug can be seeded on purpose): the recorded locked total never exceeds the GNOT the realm holds.",
		func() (bool, string) {
			locked, held := locktwinb.Locked(), ugnot("locktwinb")
			return locked <= held, ufmt.Sprintf("records %d locked, holds %d ugnot", locked, held)
		})
	LaunchB = sightglass.Register(cross(cur), "demo launchpad B: deposits are held",
		"Demo launchpad B (a bug can be seeded on purpose): the projects' recorded deposits never add up to more LCH than the realm holds.",
		func() (bool, string) {
			dep, held := launchtwinb.Deposited(), launchtwinb.Token.BalanceOf(chain.PackageAddress(ns+"launchtwinb"))
			return dep <= held, ufmt.Sprintf("records %d deposited, holds %d LCH", dep, held)
		})
}
