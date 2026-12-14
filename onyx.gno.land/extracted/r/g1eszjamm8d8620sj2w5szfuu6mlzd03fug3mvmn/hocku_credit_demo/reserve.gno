package hocku_credit_demo

import (
	"chain"
	"chain/runtime"
	"strconv"
)

var lastPositionVersion = make(map[address]uint64)

type ReservePositionView struct {
	Owner      address
	Reference  string
	StrategyID string
	Mode       string
	Basis      int64
	Version    uint64
}

type StrategyQuoteView struct {
	Available bool
	NetUgnot  int64
	Version   uint64
}

func GetReservePosition(owner address) (ReservePositionView, bool) {
	position, exists := positions[owner]
	return ReservePositionView{
		Owner: owner, Reference: position.reference, StrategyID: position.strategyID,
		Mode: position.mode, Basis: position.basis, Version: position.version,
	}, exists
}

// QuoteStrategy reports a missing or failed quote as unavailable. Zero is
// reserved for an available position with no net redeemable native value.
func QuoteStrategy(owner address) (quote StrategyQuoteView) {
	quote.Version = positions[owner].version
	if quote.Version == 0 {
		return
	}
	defer func() {
		if recover() != nil {
			quote.Available = false
		}
	}()
	quote.NetUgnot = quoteNet(owner)
	quote.Available = true
	return
}

// DeployReserve places at most amount from the signer's idle reserve into
// one strategy position. minimumOutput is its minimum net redeemable value.
func DeployReserve(cur realm, amount, minimumOutput, deadlineHeight int64, requestID string) string {
	owner := directOwner(cur)
	requireNoAttachedFunds()
	checkRequest(owner, requestID)
	positiveAmount(amount)
	positiveAmount(minimumOutput)
	if minimumOutput > amount {
		panic("invalid_strategy_limits")
	}
	height := requireStrategyDeadline(deadlineHeight)
	if _, active := positions[owner]; active {
		panic("active_strategy_position")
	}
	if amount > accounts[owner].idleReserve {
		panic("insufficient_idle_balance")
	}

	startStrategyOperation()
	defer finishStrategyOperation()
	if deployedStrategyMode == strategyModeCredit {
		requireCreditStrategy()
		reference := creditDeposit(cur, owner, amount, minimumOutput)
		basis := creditNet(owner)
		if basis == 0 {
			panic("credit_deposit_too_small")
		}
		version := advancePositionVersion(owner)
		positions[owner] = strategyPosition{
			strategyID: deployedStrategyID, reference: reference, mode: deployedStrategyMode,
			basis: basis, version: version,
		}
		recordOperation(owner, "DeployReserve", "reserve", requestID, height)
		chain.Emit("ReserveDeployed", "owner", owner.String(), "asset", nativeDenom, "strategy_id", deployedStrategyID,
			"position", reference, "basis", strconv.FormatInt(basis, 10), "version", strconv.FormatUint(version, 10))
		return reference
	}
	adapter := pinnedStrategy()
	before := nativeCash(cur)
	sendNative(cur, adapter, amount)
	result := adapterDeposit(cur, owner, amount, minimumOutput)
	basis := subtractAmount(before, nativeCash(cur), "invalid_strategy_balance_delta")
	if result.asset != nativeDenom || basis == 0 || basis > amount || basis != result.basis ||
		!validPositionReference(result.reference) || adapterOwner(result.reference) != owner {
		panic("invalid_strategy_deposit")
	}
	if positionNet(result.reference) < minimumOutput {
		panic("strategy_deposit_below_minimum")
	}

	next := accounts[owner]
	next.idleReserve = subtractAmount(next.idleReserve, basis, "insufficient_idle_balance")
	replaceAccount(cur, owner, next)
	version := advancePositionVersion(owner)
	positions[owner] = strategyPosition{
		strategyID: deployedStrategyID, reference: result.reference, mode: deployedStrategyMode,
		basis: basis, version: version,
	}
	recordOperation(owner, "DeployReserve", "reserve", requestID, height)
	chain.Emit("ReserveDeployed", "owner", owner.String(), "asset", nativeDenom, "strategy_id", deployedStrategyID,
		"position", result.reference, "basis", strconv.FormatInt(basis, 10), "version", strconv.FormatUint(version, 10))
	return result.reference
}

func advancePositionVersion(owner address) uint64 {
	version := lastPositionVersion[owner] + 1
	if version == 0 {
		panic("strategy_version_overflow")
	}
	lastPositionVersion[owner] = version
	return version
}

func requireStrategyDeadline(deadlineHeight int64) int64 {
	height := runtime.ChainHeight()
	if deadlineHeight < height {
		panic("strategy_deadline_expired")
	}
	return height
}

func positionAtVersion(owner address, version uint64) strategyPosition {
	position, exists := positions[owner]
	if !exists {
		panic("no_active_position")
	}
	if position.version != version {
		panic("stale_strategy_position")
	}
	return position
}
