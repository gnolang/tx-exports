package vault

import (
	"chain/runtime"
	"strconv"

	vmath "gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/math/v0"
	"gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/values/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/claim_escrow/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/deposit_escrow/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/strategy_idle/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/strategy_simulated/v0"
)

func decimal(value int64) string { return strconv.FormatInt(value, 10) }
func number(value int64) string  { return "\"" + decimal(value) + "\"" }

func GetVaultViewJSON() string {
	coreBalance, expectedShares := shares.BalanceOf(Address()), reservedShares()
	return "{\"schemaVersion\":1,\"profileId\":\"" + values.ProfileID + "\",\"localOnly\":true,\"epochSeconds\":" + number(values.EpochSeconds) + ",\"redemptionBudgetBps\":" + number(values.RedemptionBudgetBps) + "," +
		"\"initialized\":" + strconv.FormatBool(initialized) + ",\"phase\":\"" + phase + "\",\"epoch\":" + number(epoch) +
		",\"openedAt\":" + number(openedAt) + ",\"cutoffAt\":" + number(cutoffAt) + ",\"height\":" + number(runtime.ChainHeight()) +
		",\"activeCash\":" + number(asset.BalanceOf(Address())) + ",\"lastRealizedBacking\":" + number(lastRealizedBacking) + ",\"checkpointHeight\":" + number(checkpointHeight) +
		",\"totalShares\":" + number(shares.TotalSupply()) + ",\"lockedShares\":" + number(vmath.Add(lockedSeed, donatedShares)) +
		",\"pendingRedeemShares\":" + number(pendingRedeemShares) + ",\"depositClaimShares\":" + number(depositClaimShares) +
		",\"pendingAssets\":" + number(pendingAssets) + ",\"fundedClaims\":" + number(fundedClaims) +
		",\"controllerCount\":" + number(int64(controllerCount)) + ",\"requestCount\":" + number(int64(len(batchIDs))) +
		",\"riskPaused\":" + strconv.FormatBool(riskPaused) + ",\"financialLocked\":" + strconv.FormatBool(financialLocked) +
		",\"shareBucketsReconciled\":" + strconv.FormatBool(coreBalance == expectedShares) +
		",\"simulationEnabled\":" + strconv.FormatBool(values.SimulationEnabled && values.LocalOnly) + ",\"activeEstimate\":" + number(activeEstimate()) +
		",\"navStale\":" + strconv.FormatBool(hasExposure()) + ",\"policy\":" + GetPolicyViewJSON() +
		",\"idleStrategy\":" + strategy_idle.GetViewJSON() + ",\"simulatedStrategy\":" + strategy_simulated.GetViewJSON() +
		",\"depositEscrow\":" + deposit_escrow.GetViewJSON() + ",\"claimEscrow\":" + claim_escrow.GetViewJSON() + "}"
}

func GetRolesViewJSON() string {
	return "{\"deployer\":\"" + string(deployer) + "\",\"configAuthority\":\"" + string(configAuthority) + "\",\"keeper\":\"" + string(keeper) + "\",\"guardian\":\"" + string(guardian) + "\",\"policyVersion\":" + number(policyVersion) + "}"
}

func GetRequestViewJSON(id int64) string {
	r := getRequest(id)
	return "{\"schemaVersion\":1,\"id\":" + number(r.id) + ",\"epoch\":" + number(r.epoch) + ",\"kind\":\"" + r.kind +
		"\",\"controller\":\"" + string(r.controller) + "\",\"receiver\":\"" + string(r.controller) + "\",\"original\":" + number(r.original) +
		",\"pending\":" + number(r.pending) + ",\"floor\":" + number(r.floor) + ",\"refundable\":" + number(r.refundable) +
		",\"refunded\":" + number(r.refunded) + ",\"claimableShares\":" + number(r.claimShares) + ",\"claimableAssets\":" + number(r.claimAssets) +
		",\"claimedShares\":" + number(r.claimedShares) + ",\"claimedAssets\":" + number(r.claimedAssets) +
		",\"fulfilled\":" + number(r.fulfilled) + ",\"lastSettledEpoch\":" + number(r.lastSettledEpoch) +
		",\"createdAt\":" + number(r.createdAt) + ",\"createdHeight\":" + number(r.createdHeight) + ",\"cancelled\":" + strconv.FormatBool(r.cancelled) + "}"
}

func ListRequestIDs(controller address, cursor int64, limit int) string {
	if !controller.IsValid() || cursor < 0 || limit < 1 || limit > 64 {
		panic("vault: invalid pagination")
	}
	ids := controllerRequests[controller]
	if cursor > int64(len(ids)) {
		panic("vault: invalid cursor")
	}
	end := int64(len(ids))
	if end-cursor > int64(limit) {
		end = cursor + int64(limit)
	}
	result := "{\"ids\":["
	for i := cursor; i < end; i++ {
		if i != cursor {
			result += ","
		}
		result += number(ids[int(i)])
	}
	return result + "],\"nextCursor\":" + number(end) + ",\"hasMore\":" + strconv.FormatBool(end < int64(len(ids))) + "}"
}
