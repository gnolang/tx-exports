package hocku_credit_demo

import (
	"chain"
	"strings"
)

// An approved release pins these constants and replaces the disabled bridge
// with a static import of the reviewed adapter. There is no runtime setter.
const (
	deployedAdapterPath     = ""
	deployedAdapterRevision = ""
)

const (
	strategyModeExternal   = "external"
	strategyModeSimulation = "simulation"
	strategyModeCredit     = "hocku-credit"
)

type adapterBinding struct {
	id       string
	path     string
	revision string
	asset    string
}

type depositResult struct {
	reference string
	basis     int64
	asset     string
}

type redemptionResult struct {
	reference string
	received  int64
	asset     string
}

var strategyBusy bool

func startStrategyOperation() {
	if strategyBusy {
		panic("strategy_operation_in_progress")
	}
	strategyBusy = true
}

func finishStrategyOperation() {
	strategyBusy = false
}

func pinnedStrategy() address {
	if (deployedStrategyMode != strategyModeExternal && deployedStrategyMode != strategyModeSimulation) ||
		deployedAdapterPath == "" || deployedAdapterRevision == "" {
		panic("strategy_unavailable")
	}
	binding := adapterIdentity()
	if binding.id != deployedStrategyID || binding.path != deployedAdapterPath ||
		binding.revision != deployedAdapterRevision || binding.asset != nativeDenom {
		panic("strategy_binding_mismatch")
	}
	return chain.PackageAddress(deployedAdapterPath)
}

func requireOwnedPosition(owner address, position strategyPosition) {
	if position.reference == "" {
		panic("no_active_position")
	}
	if position.strategyID != deployedStrategyID || position.mode != deployedStrategyMode ||
		adapterOwner(position.reference) != owner {
		panic("strategy_position_mismatch")
	}
}

// Credit positions live entirely in this realm. Their reference is derived
// from the owner, so there is no adapter callback to authenticate.
func requireOwnedCreditPosition(owner address, position strategyPosition) {
	if position.reference == "" {
		panic("no_active_position")
	}
	if position.strategyID != creditStrategyID || position.mode != strategyModeCredit ||
		position.reference != creditReference(owner) {
		panic("strategy_position_mismatch")
	}
}

func validPositionReference(reference string) bool {
	return len(reference) > 0 && len(reference) <= 128 && strings.TrimSpace(reference) == reference
}

// quoteNet is the strict on-chain read used by future sweep logic. There is
// no RPC price input. The adapter must quote conservatively after exit and
// conversion costs in native ugnot, with unavailable distinct from zero.
func quoteNet(owner address) int64 {
	if deployedStrategyMode == strategyModeCredit {
		requireCreditStrategy()
		position := positions[owner]
		requireOwnedCreditPosition(owner, position)
		return creditNet(owner)
	}
	pinnedStrategy()
	position := positions[owner]
	requireOwnedPosition(owner, position)
	return positionNet(position.reference)
}

func positionNet(reference string) int64 {
	value, asset, available := adapterQuoteNet(reference)
	if !available {
		panic("strategy_quote_unavailable")
	}
	if asset != nativeDenom || value < 0 {
		panic("invalid_strategy_quote")
	}
	return value
}

// redeemNative checks the adapter's receipt against the observed native
// cash increase. The caller still owns ledger credit and position metadata.
// P08 applies the surplus and post-operation floor around partial redemption.
func redeemNative(cur realm, owner address, maximum, minimum int64, full bool) int64 {
	if directOwner(cur) != owner {
		panic("unauthorized")
	}
	requireNoAttachedFunds()
	if minimum < 0 || (!full && (maximum <= 0 || minimum > maximum)) {
		panic("invalid_strategy_limits")
	}
	startStrategyOperation()
	defer finishStrategyOperation()
	if deployedStrategyMode == strategyModeCredit {
		requireCreditStrategy()
		position := positions[owner]
		requireOwnedCreditPosition(owner, position)
		return creditRedeem(cur, owner, maximum, minimum, full)
	}
	pinnedStrategy()
	position := positions[owner]
	requireOwnedPosition(owner, position)
	before := nativeCash(cur)
	var result redemptionResult
	if full {
		result = adapterRedeemAll(cur, owner, position.reference, minimum)
	} else {
		result = adapterRedeemPartial(cur, owner, position.reference, maximum, minimum)
	}
	received := subtractAmount(nativeCash(cur), before, "invalid_strategy_balance_delta")
	if result.asset != nativeDenom || result.reference != position.reference || result.received != received {
		panic("invalid_strategy_redemption")
	}
	if received < minimum {
		panic("strategy_payout_below_minimum")
	}
	if !full && (received == 0 || received > maximum) {
		panic("invalid_strategy_payout")
	}
	afterOwner := adapterOwner(position.reference)
	if (full && afterOwner != "") || (!full && afterOwner != owner) {
		panic("invalid_strategy_position_after_redemption")
	}
	return received
}
