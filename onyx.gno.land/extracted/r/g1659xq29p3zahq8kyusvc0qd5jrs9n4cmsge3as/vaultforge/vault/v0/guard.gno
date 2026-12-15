package vault

import (
	"chain"
	"strconv"
	"time"

	vmath "gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/math/v0"
	"gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/values/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/claim_escrow/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/deposit_escrow/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/strategy_idle/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/strategy_simulated/v0"
)

var idleAllocated, simulatedAllocated, epochGrossOutflow, epochRiskOperations, epochSimulationProfit, lastOperationID int64
var keeperRevoked bool

func allocation() int64 { return vmath.Add(idleAllocated, simulatedAllocated) }
func activeEstimate() int64 {
	return vmath.Add(asset.BalanceOf(Address()), vmath.Add(strategy_idle.Balance(), strategy_simulated.Balance()))
}
func hasExposure() bool {
	return allocation() != 0 || strategy_idle.Balance() != 0 || strategy_simulated.Balance() != 0
}

func adapterAddress(id string) address {
	switch id {
	case "idle":
		return strategy_idle.Address()
	case "simulated":
		if !values.SimulationEnabled || !values.LocalOnly {
			panic("guard: simulation disabled")
		}
		return strategy_simulated.Address()
	default:
		panic("guard: unknown adapter")
	}
}

func checkOperationIdentity(epochID, operationID, expectedPolicy, deadline, now int64) {
	if epochID != epoch || expectedPolicy != policyVersion {
		panic("guard: epoch or policy mismatch")
	}
	if operationID != vmath.Add(lastOperationID, 1) {
		panic("guard: operation ID already used or out of order")
	}
	if deadline < now || deadline > cutoffAt || deadline-now > values.MaxOperationSeconds {
		panic("guard: invalid deadline")
	}
}

func requireRisk(cur realm, epochID, operationID, expectedPolicy, deadline int64) {
	requireInitialized()
	if cur.Previous().Address() != keeper || keeperRevoked {
		panic("guard: authorized keeper only")
	}
	requireOpen()
	checkOperationIdentity(epochID, operationID, expectedPolicy, deadline, time.Now().Unix())
	if riskPaused || !deposit_escrow.IsSolvent() || !claim_escrow.IsSolvent() || activeEstimate() <= 0 {
		panic("guard: risk unavailable")
	}
	if epochRiskOperations >= values.MaxEpochRiskOperations {
		panic("guard: epoch operation limit")
	}
}

func checkAllocationBudget(amount, active, gross, cash int64) {
	if amount <= 0 || amount > values.MaxOperationInput {
		panic("guard: per-operation input limit")
	}
	if vmath.Add(active, amount) > values.MaxActiveAllocation {
		panic("guard: active allocation limit")
	}
	if vmath.Add(gross, amount) > values.MaxEpochGrossOutflow {
		panic("guard: epoch gross outflow limit")
	}
	if amount > cash {
		panic("guard: insufficient active cash; protected escrows excluded")
	}
}

func consumeRisk(operationID int64) {
	lastOperationID = operationID
	epochRiskOperations = vmath.Add(epochRiskOperations, 1)
}

func Allocate(cur realm, adapterID string, epochID, operationID, expectedPolicy, deadline, amount int64) {
	requireRisk(cur, epochID, operationID, expectedPolicy, deadline)
	receiver := adapterAddress(adapterID)
	checkAllocationBudget(amount, allocation(), epochGrossOutflow, asset.BalanceOf(Address()))
	begin()
	before, receiverBefore := asset.BalanceOf(Address()), asset.BalanceOf(receiver)
	// Reserve gross budget before external dispatch. A return never releases it.
	epochGrossOutflow = vmath.Add(epochGrossOutflow, amount)
	if err := asset.RealmTeller(0, cur).Transfer(0, cur, receiver, amount); err != nil {
		panic(err)
	}
	if vmath.Sub(before, asset.BalanceOf(Address())) != amount || vmath.Sub(asset.BalanceOf(receiver), receiverBefore) != amount {
		panic("guard: allocation receipt mismatch")
	}
	if adapterID == "idle" {
		strategy_idle.RecordAllocation(cross(cur), epochID, operationID, expectedPolicy, amount, receiverBefore, deadline)
		idleAllocated = vmath.Add(idleAllocated, amount)
	} else {
		strategy_simulated.RecordAllocation(cross(cur), epochID, operationID, expectedPolicy, amount, receiverBefore, deadline)
		simulatedAllocated = vmath.Add(simulatedAllocated, amount)
	}
	consumeRisk(operationID)
	finish()
	chain.Emit("CapitalAllocated", "adapter", adapterID, "epoch", decimal(epochID), "operation", decimal(operationID), "amount", decimal(amount), "grossOutflow", decimal(epochGrossOutflow))
}

// Safe return has no caller-selected destination or amount. Any caller may
// return all capital to core, including after pause/revocation or cutoff.
func ReturnCapital(cur realm, adapterID string, epochID, operationID int64) int64 {
	requireInitialized()
	adapterAddress(adapterID)
	if phase != "OPEN" || epochID != epoch || operationID != vmath.Add(lastOperationID, 1) {
		panic("guard: invalid return context")
	}
	begin()
	amount := returnAdapter(cur, adapterID)
	lastOperationID = operationID
	finish()
	return amount
}

func returnAdapter(cur realm, adapterID string) int64 {
	if !cur.IsCurrent() {
		panic("guard: stale realm handle")
	}
	before := asset.BalanceOf(Address())
	var amount int64
	if adapterID == "idle" {
		amount = strategy_idle.ReturnAll(cross(cur))
		idleAllocated = 0
	} else {
		amount = strategy_simulated.ReturnAll(cross(cur))
		simulatedAllocated = 0
	}
	if vmath.Sub(asset.BalanceOf(Address()), before) != amount {
		panic("guard: return receipt mismatch")
	}
	return amount
}

func returnStrategies(cur realm) {
	returnAdapter(cur, "idle")
	returnAdapter(cur, "simulated")
}

func SimulateProfit(cur realm, epochID, operationID, expectedPolicy, deadline, amount int64) {
	requireRisk(cur, epochID, operationID, expectedPolicy, deadline)
	adapterAddress("simulated")
	if amount <= 0 || amount > values.MaxSimulationProfit || vmath.Add(epochSimulationProfit, amount) > values.MaxEpochSimulationProfit {
		panic("guard: simulation profit limit")
	}
	begin()
	strategy_simulated.ApplyProfit(cross(cur), epochID, operationID, expectedPolicy, amount, deadline)
	epochSimulationProfit = vmath.Add(epochSimulationProfit, amount)
	consumeRisk(operationID)
	finish()
}

func SimulateLoss(cur realm, epochID, operationID, expectedPolicy, deadline, amount int64) {
	requireRisk(cur, epochID, operationID, expectedPolicy, deadline)
	adapterAddress("simulated")
	if amount <= 0 || amount > values.MaxOperationInput {
		panic("guard: per-operation input limit")
	}
	begin()
	strategy_simulated.ApplyLoss(cross(cur), epochID, operationID, expectedPolicy, amount, deadline)
	consumeRisk(operationID)
	finish()
}

func RevokeKeeper(cur realm) {
	requireInitialized()
	if cur.Previous().Address() != guardian {
		panic("guard: guardian only")
	}
	begin()
	keeperRevoked = true
	finish()
	chain.Emit("KeeperRevoked", "keeper", string(keeper))
}

func GetPolicyViewJSON() string {
	return "{\"schemaVersion\":1,\"policyVersion\":" + number(policyVersion) + ",\"simulationEnabled\":" + strconv.FormatBool(values.SimulationEnabled && values.LocalOnly) +
		",\"keeperRevoked\":" + strconv.FormatBool(keeperRevoked) + ",\"maxActiveAllocation\":" + number(values.MaxActiveAllocation) + ",\"maxOperationInput\":" + number(values.MaxOperationInput) +
		",\"maxEpochGrossOutflow\":" + number(values.MaxEpochGrossOutflow) + ",\"maxEpochRiskOperations\":" + number(values.MaxEpochRiskOperations) + ",\"maxOperationSeconds\":" + number(values.MaxOperationSeconds) +
		",\"maxSimulationProfit\":" + number(values.MaxSimulationProfit) + ",\"maxEpochSimulationProfit\":" + number(values.MaxEpochSimulationProfit) + ",\"simulationLifetimeCap\":" + number(values.SimulationLifetimeCap) +
		",\"idleAllocated\":" + number(idleAllocated) + ",\"simulatedAllocated\":" + number(simulatedAllocated) + ",\"epochGrossOutflow\":" + number(epochGrossOutflow) +
		",\"epochRiskOperations\":" + number(epochRiskOperations) + ",\"epochSimulationProfit\":" + number(epochSimulationProfit) + ",\"lastOperationID\":" + number(lastOperationID) + ",\"nextOperationID\":" + number(vmath.Add(lastOperationID, 1)) + "}"
}
