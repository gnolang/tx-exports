package vault

import (
	"strconv"
	"strings"

	vmath "gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/math/v0"
	"gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/values/v0"
)

func Render(path string) string {
	if len(path) > 128 {
		return "# VaultForge\n\nRoute too long."
	}
	parts := strings.Split(strings.Trim(path, "/"), "/")
	badge := "# VaultForge — Onyx testnet vfUSD\n\nTest asset; no dollar backing. Simulation enabled: " + strconv.FormatBool(values.SimulationEnabled && values.LocalOnly) + ".\n\n"
	if path == "" || path == "/" || path == "status" {
		return badge + "Phase: " + phase + " | Epoch: " + decimal(epoch) + "\n\nActive cash: " + vmath.FormatUnits(asset.BalanceOf(Address()), 6) +
			" vfUSD\n\nEstimated active assets: " + vmath.FormatUnits(activeEstimate(), 6) + " vfUSD. NAV stale while allocated: " + strconv.FormatBool(hasExposure()) +
			"\n\nLast realized backing: " + vmath.FormatUnits(lastRealizedBacking, 6) + " vfUSD at height " + decimal(checkpointHeight) +
			"\n\nPending deposits: " + vmath.FormatUnits(pendingAssets, 6) + " | Funded claims: " + vmath.FormatUnits(fundedClaims, 6) +
			"\n\nCutoff chain Unix seconds: " + decimal(cutoffAt) + "\n\nRoutes: policy, epochs/ID, requests/ID, claims."
	}
	if len(parts) == 1 && parts[0] == "policy" {
		return badge + "## Immutable AgentGuard policy\n\nKeeper: " + string(keeper) + " | Revoked: " + strconv.FormatBool(keeperRevoked) +
			"\n\nVersion: " + decimal(policyVersion) + " | Risk paused: " + strconv.FormatBool(riskPaused) +
			"\n\nAdapters: idle, simulated. Recipients are fixed; GnoSwap is disabled.\n\nCost-basis allocation limit: " + vmath.FormatUnits(values.MaxActiveAllocation, 6) +
			" vfUSD | Per operation: " + vmath.FormatUnits(values.MaxOperationInput, 6) + "\n\nEpoch gross outflow: " + vmath.FormatUnits(epochGrossOutflow, 6) + " / " + vmath.FormatUnits(values.MaxEpochGrossOutflow, 6) +
			"\n\nRisk operations: " + decimal(epochRiskOperations) + " / " + decimal(values.MaxEpochRiskOperations) + " | Next operation ID: " + decimal(vmath.Add(lastOperationID, 1)) +
			"\n\nSimulation grants are bounded test issuance, not investment yield. Losses transfer only allocated capital to the fixed loss sink."
	}
	if len(parts) == 1 && parts[0] == "claims" {
		return badge + "## Claim instructions\n\nUse the wallet that controls the request. Read requests/ID before signing.\n\nCall ClaimDeposit(ID) for already minted shares, ClaimRedeem(ID) for funded assets, or ClaimRefund(ID) for refundable deposits. The recipient is fixed to the controller.\n\nPending redemptions and funded assets are independent. Cancellation returns only the pending shares. Repeated claims pay zero. Intact escrows remain payable during active-capital loss; an impaired bucket freezes every claimant."
	}
	if len(parts) != 2 || (parts[0] != "epochs" && parts[0] != "requests") {
		return badge + "Unknown route. Use policy, epochs/ID, requests/ID or claims."
	}
	id, err := strconv.ParseInt(parts[1], 10, 64)
	if err != nil || id <= 0 || decimal(id) != parts[1] {
		return badge + "Invalid ID."
	}
	if parts[0] == "epochs" {
		e := epochs[id]
		if e == nil {
			return badge + "Epoch snapshot not available; closing may not have begun."
		}
		return badge + "## Epoch " + decimal(id) + "\n\nSnapshot hash: " + e.hash + "\n\nFrozen backing / supply: " + decimal(e.backing) + " / " + decimal(e.supply) +
			" base units\n\nFixed redemption budget: " + decimal(e.budget) + "\n\nFinalized: " + strconv.FormatBool(e.finalized) + " | Requests: " + decimal(int64(len(e.requests))) +
			"\n\nA blank hash means pricing is unavailable. Complete unwind before finalizing with the published hash."
	}
	r := requests[id]
	if r == nil {
		return badge + "Unknown request."
	}
	return badge + "## Request " + decimal(id) + " — " + r.kind + "\n\nController and fixed receiver: " + string(r.controller) + "\n\nCurrent epoch: " + decimal(r.epoch) +
		"\n\nOriginal / pending / floor base units: " + decimal(r.original) + " / " + decimal(r.pending) + " / " + decimal(r.floor) +
		"\n\nClaimable shares: " + vmath.FormatUnits(r.claimShares, 6) + " | Funded assets: " + vmath.FormatUnits(r.claimAssets, 6) + " | Refundable: " + vmath.FormatUnits(r.refundable, 6) +
		"\n\nClaims never reprice. Use the claims route for signing instructions."
}
