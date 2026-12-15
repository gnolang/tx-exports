package vfusd

import (
	"chain"
	"strconv"

	vmath "gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/math/v0"
	"gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/values/v0"
)

var simulationIssued int64

func SimulationIssued() int64 { return simulationIssued }

func nextSimulationGrant(total, initial, simulated, amount int64) (int64, int64, int64) {
	if !values.SimulationEnabled || !values.LocalOnly || amount <= 0 || amount > values.MaxSimulationProfit {
		panic("vfUSD: simulation disabled or grant too large")
	}
	newTotal, newInitial := nextInitialGrant(total, initial, amount)
	newSimulated := vmath.Add(simulated, amount)
	if newSimulated > values.SimulationLifetimeCap {
		panic("vfUSD: simulation lifetime cap")
	}
	return newTotal, newInitial, newSimulated
}

// Fixed receiver and exact realm identity. The adapter separately requires
// allocated capital and a core-authorized, bounded simulation operation.
func GrantSimulation(cur realm, amount int64) {
	if cur.Previous().PkgPath() != values.SimulatedStrategyPath || cur.Previous().Address() != chain.PackageAddress(values.SimulatedStrategyPath) {
		panic("vfUSD: simulated adapter only")
	}
	total, initial, simulated := nextSimulationGrant(lifetimeIssued, initialTestIssued, simulationIssued, amount)
	if err := ledger.Mint(chain.PackageAddress(values.SimulatedStrategyPath), amount); err != nil {
		panic(err)
	}
	lifetimeIssued, initialTestIssued, simulationIssued = total, initial, simulated
	chain.Emit("SimulatedProfitGrant", "receiver", string(chain.PackageAddress(values.SimulatedStrategyPath)), "amount", strconv.FormatInt(amount, 10), "simulationIssued", strconv.FormatInt(simulationIssued, 10))
}
