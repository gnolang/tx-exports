package strategy_simulated

import (
	"chain"
	vmath "gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/math/v0"
	"gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/values/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/test_asset/vfusd/v0"
	"strconv"
	"time"
)

var principal, lossSpent, allocationEpoch, grossOutflow, lastOperationID int64
var riskOperations int64
var locked bool

func Address() address { return chain.PackageAddress(values.SimulatedStrategyPath) }
func Balance() int64   { return vfusd.BalanceOf(Address()) }
func Principal() int64 { return principal }

func begin(cur realm) {
	if cur.Previous().PkgPath() != values.CorePath || cur.Previous().Address() != chain.PackageAddress(values.CorePath) {
		panic("strategy: core only")
	}
	if locked {
		panic("strategy: locked")
	}
	locked = true
}

func RecordAllocation(cur realm, epochID, operationID, policy, amount, beforeBalance, deadline int64) {
	begin(cur)
	if policy != 1 || epochID <= 0 || epochID < allocationEpoch || operationID <= lastOperationID || amount <= 0 || amount > values.MaxOperationInput ||
		deadline < time.Now().Unix() || deadline-time.Now().Unix() > values.MaxOperationSeconds {
		panic("strategy: invalid allocation context")
	}
	if epochID != allocationEpoch {
		if principal != 0 {
			panic("strategy: unresolved prior allocation")
		}
		allocationEpoch, grossOutflow, riskOperations = epochID, 0, 0
	}
	if riskOperations >= values.MaxEpochRiskOperations {
		panic("strategy: epoch operation limit")
	}
	if vmath.Add(principal, amount) > values.MaxActiveAllocation || vmath.Add(grossOutflow, amount) > values.MaxEpochGrossOutflow {
		panic("strategy: allocation budget")
	}
	if vmath.Sub(Balance(), beforeBalance) != amount {
		panic("strategy: allocation receipt mismatch")
	}
	principal, grossOutflow = vmath.Add(principal, amount), vmath.Add(grossOutflow, amount)
	lastOperationID = operationID
	riskOperations = vmath.Add(riskOperations, 1)
	locked = false
	chain.Emit("StrategyAllocated", "adapter", "simulated", "epoch", strconv.FormatInt(epochID, 10), "operation", strconv.FormatInt(operationID, 10), "amount", strconv.FormatInt(amount, 10))
}

// No receiver, teller, approval or arbitrary spending interface. Returning is
// safe even when a keeper is revoked, the vault is paused or all funds lost.
func ReturnAll(cur realm) int64 {
	begin(cur)
	amount := Balance()
	token := vfusd.GetToken()
	before := token.BalanceOf(chain.PackageAddress(values.CorePath))
	principal, lossSpent = 0, 0
	if amount > 0 {
		if err := token.RealmTeller(0, cur).Transfer(0, cur, chain.PackageAddress(values.CorePath), amount); err != nil {
			panic(err)
		}
	}
	if Balance() != 0 || vmath.Sub(token.BalanceOf(chain.PackageAddress(values.CorePath)), before) != amount {
		panic("strategy: return receipt mismatch")
	}
	locked = false
	chain.Emit("StrategyReturned", "adapter", "simulated", "amount", strconv.FormatInt(amount, 10))
	return amount
}

func GetViewJSON() string {
	return "{\"schemaVersion\":1,\"adapterId\":\"simulated\",\"simulationEnabled\":" + strconv.FormatBool(values.SimulationEnabled && values.LocalOnly) + ",\"principal\":\"" + strconv.FormatInt(principal, 10) + "\",\"balance\":\"" + strconv.FormatInt(Balance(), 10) + "\",\"lossSpent\":\"" + strconv.FormatInt(lossSpent, 10) + "\",\"epoch\":\"" + strconv.FormatInt(allocationEpoch, 10) + "\",\"grossOutflow\":\"" + strconv.FormatInt(grossOutflow, 10) + "\",\"lastOperationID\":\"" + strconv.FormatInt(lastOperationID, 10) + "\"}"
}

func Render(path string) string {
	return "# VaultForge simulated adapter\n\nTest issuance is not investment yield. No dollar backing.\n\nFixed return receiver: core only.\n\nPrincipal base units: " + strconv.FormatInt(principal, 10)
}
