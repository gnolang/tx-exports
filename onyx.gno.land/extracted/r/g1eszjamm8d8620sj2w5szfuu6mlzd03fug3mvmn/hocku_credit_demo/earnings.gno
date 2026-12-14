package hocku_credit_demo

import (
	"chain"
	"chain/runtime"
	"strconv"
)

const (
	sweepNoPosition  = "no_position"
	sweepUnavailable = "unavailable"
	sweepAvailable   = "available"
)

type SweepQuoteView struct {
	Status   string
	Basis    int64
	NetUgnot int64
	Eligible int64
	Version  uint64
	Height   int64
}

// QuoteSweep is a preview from committed state. A sweep repeats valuation
// in its own transaction, then checks the net value again after redemption.
func QuoteSweep(owner address) SweepQuoteView {
	height := runtime.ChainHeight()
	position, exists := positions[owner]
	if !exists {
		return SweepQuoteView{Status: sweepNoPosition, Height: height}
	}
	quote := SweepQuoteView{
		Status: sweepUnavailable, Basis: position.basis, Version: position.version, Height: height,
	}
	net := QuoteStrategy(owner)
	if net.Available {
		quote.Status = sweepAvailable
		quote.NetUgnot = net.NetUgnot
		quote.Eligible = eligibleEarnings(net.NetUgnot, position.basis)
	}
	return quote
}

func eligibleEarnings(net, basis int64) int64 {
	if net <= basis {
		return 0
	}
	return net - basis
}

// SweepEarnings credits the goal only with realized native cash received
// above the deployed basis. Gas remains a separate wallet transaction cost.
func SweepEarnings(cur realm, maximum, minimum int64, expectedVersion uint64, deadlineHeight int64, requestID string) int64 {
	owner := directOwner(cur)
	requireNoAttachedFunds()
	checkRequest(owner, requestID)
	positiveAmount(maximum)
	if minimum < 0 || minimum > maximum {
		panic("invalid_strategy_limits")
	}
	height := requireStrategyDeadline(deadlineHeight)
	position := positionAtVersion(owner, expectedVersion)
	eligible := eligibleEarnings(quoteNet(owner), position.basis)
	if eligible == 0 {
		panic("no_eligible_earnings")
	}
	if maximum > eligible {
		maximum = eligible
	}
	if minimum > maximum {
		panic("strategy_payout_below_minimum")
	}
	received := redeemNative(cur, owner, maximum, minimum, false)
	if quoteNet(owner) < position.basis {
		panic("strategy_principal_floor_violation")
	}

	creditGoal(cur, owner, received)
	position.version = advancePositionVersion(owner)
	positions[owner] = position
	recordOperation(owner, "SweepEarnings", strconv.FormatUint(expectedVersion, 10), requestID, height)
	chain.Emit("EarningsSwept", "owner", owner.String(), "asset", nativeDenom,
		"strategy_id", position.strategyID, "position", position.reference,
		"received", strconv.FormatInt(received, 10), "basis", strconv.FormatInt(position.basis, 10),
		"version", strconv.FormatUint(position.version, 10))
	return received
}
