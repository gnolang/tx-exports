package strategy_simulated

import (
	"chain"
	"strconv"
	"time"

	vmath "gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/math/v0"
	"gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/values/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/test_asset/vfusd/v0"
)

var profitEpoch, epochProfit int64

func simulationContext(epochID, operationID, policy, deadline int64) {
	if riskOperations >= values.MaxEpochRiskOperations {
		panic("strategy: epoch operation limit")
	}
	if !values.SimulationEnabled || !values.LocalOnly || principal <= 0 || policy != 1 || epochID != allocationEpoch || operationID <= lastOperationID ||
		deadline < time.Now().Unix() || deadline-time.Now().Unix() > values.MaxOperationSeconds {
		panic("strategy: invalid simulation context")
	}
}

func ApplyProfit(cur realm, epochID, operationID, policy, amount, deadline int64) {
	begin(cur)
	simulationContext(epochID, operationID, policy, deadline)
	if profitEpoch != epochID {
		profitEpoch, epochProfit = epochID, 0
	}
	if Balance() <= 0 || amount <= 0 || amount > values.MaxSimulationProfit || vmath.Add(epochProfit, amount) > values.MaxEpochSimulationProfit {
		panic("strategy: simulation profit budget")
	}
	before := Balance()
	vfusd.GrantSimulation(cross(cur), amount)
	if vmath.Sub(Balance(), before) != amount {
		panic("strategy: profit receipt mismatch")
	}
	epochProfit = vmath.Add(epochProfit, amount)
	lastOperationID = operationID
	riskOperations = vmath.Add(riskOperations, 1)
	locked = false
	chain.Emit("SimulatedProfit", "epoch", strconv.FormatInt(epochID, 10), "operation", strconv.FormatInt(operationID, 10), "amount", strconv.FormatInt(amount, 10))
}

func ApplyLoss(cur realm, epochID, operationID, policy, amount, deadline int64) {
	begin(cur)
	simulationContext(epochID, operationID, policy, deadline)
	if amount <= 0 || amount > values.MaxOperationInput || amount > Balance() || vmath.Add(lossSpent, amount) > principal {
		panic("strategy: loss exceeds allocated capital")
	}
	token := vfusd.GetToken()
	sink := chain.PackageAddress(values.SimulationLossSinkPath)
	before, sinkBefore := Balance(), token.BalanceOf(sink)
	lossSpent = vmath.Add(lossSpent, amount)
	if err := token.RealmTeller(0, cur).Transfer(0, cur, sink, amount); err != nil {
		panic(err)
	}
	if vmath.Sub(before, Balance()) != amount || vmath.Sub(token.BalanceOf(sink), sinkBefore) != amount {
		panic("strategy: loss receipt mismatch")
	}
	lastOperationID = operationID
	riskOperations = vmath.Add(riskOperations, 1)
	locked = false
	chain.Emit("SimulatedLoss", "epoch", strconv.FormatInt(epochID, 10), "operation", strconv.FormatInt(operationID, 10), "amount", strconv.FormatInt(amount, 10), "sink", string(sink))
}
