package hocku_credit_demo

import (
	"chain"
	"chain/runtime"
	"strconv"
)

// ExitStrategy closes the reviewed position, even below basis. A zero
// minimum explicitly permits a full exit with no native proceeds.
func ExitStrategy(cur realm, minimum int64, expectedVersion uint64, deadlineHeight int64, requestID string) int64 {
	owner := directOwner(cur)
	requireNoAttachedFunds()
	checkRequest(owner, requestID)
	height := requireStrategyDeadline(deadlineHeight)
	position := positionAtVersion(owner, expectedVersion)
	received := redeemNative(cur, owner, 0, minimum, true)
	creditIdle(cur, owner, received)
	delete(positions, owner)
	recordOperation(owner, "ExitStrategy", strconv.FormatUint(expectedVersion, 10), requestID, height)
	chain.Emit("StrategyExited", "owner", owner.String(), "asset", nativeDenom,
		"strategy_id", position.strategyID, "position", position.reference,
		"basis", strconv.FormatInt(position.basis, 10), "received", strconv.FormatInt(received, 10))
	return received
}

func WithdrawGoal(cur realm, amount int64, requestID string) {
	withdrawAndRecord(cur, goalLedger, "WithdrawGoal", "GoalWithdrawn", amount, requestID)
}

func WithdrawIdle(cur realm, amount int64, requestID string) {
	withdrawAndRecord(cur, idleLedger, "WithdrawIdle", "IdleWithdrawn", amount, requestID)
}

func withdrawAndRecord(cur realm, ledger, method, event string, amount int64, requestID string) {
	owner := directOwner(cur)
	checkRequest(owner, requestID)
	withdrawCash(cur, ledger, amount)
	recordOperation(owner, method, ledger, requestID, runtime.ChainHeight())
	chain.Emit(event, "owner", owner.String(), "asset", nativeDenom, "amount", strconv.FormatInt(amount, 10))
}
