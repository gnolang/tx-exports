package vault

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"time"

	vmath "gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/math/v0"
	"gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/values/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/claim_escrow/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/deposit_escrow/v0"
)

// Value copies stay private to this realm. Claims can consume old entitlements
// while READY without changing these frozen pricing inputs.
type frozenRequest struct {
	id, original, pending, floor int64
	kind                         string
	controller                   address
}

type epochRecord struct {
	id, policy, cutoff, backing, supply, budget, height                    int64
	lockedAtSnapshot                                                       int64
	hash                                                                   string
	requests                                                               []frozenRequest
	finalized                                                              bool
	backingAfter, supplyAfter, admitted, minted, burned, reserved, surplus int64
}

var epochs = make(map[int64]*epochRecord)

// Health counts core cash plus adapter balances; cost basis is a policy
// limit, never additional backing. Protected P/R assets are excluded.
func healthPhase(cash, supply int64, depositsSolvent, claimsSolvent bool) string {
	if !depositsSolvent || !claimsSolvent {
		return "RECOVERY"
	}
	if cash == 0 && supply > 0 {
		return "INSOLVENT"
	}
	return ""
}

func RefreshHealth(cur realm) string {
	begin()
	requireInitialized()
	if unhealthy := healthPhase(activeEstimate(), shares.TotalSupply(), deposit_escrow.IsSolvent(), claim_escrow.IsSolvent()); unhealthy != "" {
		phase = unhealthy
	} else if e := epochs[epoch]; e != nil && !e.finalized && asset.BalanceOf(Address()) < e.backing {
		phase = "RECOVERY"
	}
	// Recovery never silently resumes pricing or resets frozen inputs.
	finish()
	return phase
}

func BeginClose(cur realm, id int64) string {
	begin()
	requireInitialized()
	if id != epoch {
		panic("vault: epoch mismatch")
	}
	if e := epochs[id]; e != nil {
		finish()
		return e.hash
	}
	if phase != "OPEN" || time.Now().Unix() < cutoffAt {
		panic("vault: cutoff not reached")
	}
	phase = "CLOSING"
	e := &epochRecord{id: id, policy: policyVersion, cutoff: cutoffAt, supply: shares.TotalSupply()}
	for _, requestID := range batchIDs {
		r := getRequest(requestID)
		f := frozenRequest{r.id, r.original, r.pending, r.floor, r.kind, r.controller}
		e.requests = append(e.requests, f)
	}
	epochs[id] = e
	if hasExposure() {
		phase = "UNWINDING"
		finish()
		return ""
	}
	freezeReady(e)
	finish()
	return e.hash
}

// Closing freezes requests first; pricing waits for every adapter to return.
func UnwindStep(cur realm, id, operationID int64) {
	requireInitialized()
	if id != epoch || (phase != "UNWINDING" && phase != "INSOLVENT" && phase != "RECOVERY") || operationID != vmath.Add(lastOperationID, 1) {
		panic("guard: invalid unwind context")
	}
	begin()
	returnStrategies(cur)
	lastOperationID = operationID
	if phase == "UNWINDING" {
		freezeReady(epochs[id])
	}
	finish()
	chain.Emit("UnwindCompleted", "epoch", decimal(id), "operation", decimal(operationID), "phase", phase)
}

func freezeReady(e *epochRecord) {
	if e == nil || hasExposure() || shares.TotalSupply() != e.supply {
		panic("vault: unresolved close exposure")
	}
	if unhealthy := healthPhase(asset.BalanceOf(Address()), shares.TotalSupply(), deposit_escrow.IsSolvent(), claim_escrow.IsSolvent()); unhealthy != "" {
		phase = unhealthy
		return
	}
	if values.RedemptionBudgetBps < 0 || values.RedemptionBudgetBps > 10_000 {
		panic("vault: invalid immutable budget")
	}
	e.backing, e.height = asset.BalanceOf(Address()), runtime.ChainHeight()
	e.lockedAtSnapshot = vmath.Add(lockedSeed, donatedShares)
	e.budget = vmath.MulDivFloor(e.backing, values.RedemptionBudgetBps, 10_000)
	identity := "vaultforge.snapshot.v1|" + runtime.ChainID() + "|" + values.CorePath + "|" + values.ProfileID + "|" + assetID + "|" + shares.ID() + "|" +
		decimal(e.id) + "|" + decimal(e.policy) + "|" + decimal(e.cutoff) + "|" + decimal(e.backing) + "|" + decimal(e.supply) + "|" + decimal(e.budget) + "|" + decimal(e.lockedAtSnapshot)
	for _, f := range e.requests {
		identity += "|" + decimal(f.id) + ":" + f.kind + ":" + string(f.controller) + ":" + decimal(f.original) + ":" + decimal(f.pending) + ":" + decimal(f.floor)
	}
	digest := sha256.Sum256([]byte(identity))
	e.hash = hex.EncodeToString(digest[:])
	lastRealizedBacking, checkpointHeight = e.backing, e.height
	phase = "READY"
	chain.Emit("EpochReady", "epoch", decimal(e.id), "snapshot", e.hash, "backing", decimal(e.backing), "supply", decimal(e.supply), "budget", decimal(e.budget))
}

func frozenPlan(e *epochRecord) vmath.Plan {
	var deposits []vmath.Deposit
	var redemptions []vmath.Redemption
	for _, f := range e.requests {
		r := getRequest(f.id)
		if r.epoch != e.id || r.original != f.original || r.pending != f.pending || r.floor != f.floor || r.kind != f.kind || r.controller != f.controller {
			panic("vault: frozen request mismatch")
		}
		if f.pending == 0 {
			continue
		}
		if f.kind == "DEPOSIT" {
			deposits = append(deposits, vmath.Deposit{f.id, f.pending, f.floor})
		} else if f.kind == "REDEEM" {
			redemptions = append(redemptions, vmath.Redemption{f.id, f.pending, f.original, f.floor})
		} else {
			panic("vault: unknown request kind")
		}
	}
	return vmath.BuildPlan(vmath.Snapshot{e.backing, e.supply, pendingAssets, fundedClaims, vmath.Add(lockedSeed, donatedShares), e.budget}, deposits, redemptions)
}

// The expected hash binds a keeper's transaction to one published snapshot.
// Every financial effect and publication below is one atomic chain transaction.
func FinalizeEpoch(cur realm, id int64, expectedHash string) {
	begin()
	requireInitialized()
	e := epochs[id]
	if e == nil || e.hash == "" || e.hash != expectedHash {
		panic("vault: snapshot mismatch")
	}
	if e.finalized {
		finish()
		return
	}
	if allocation() != 0 || id != epoch || phase != "READY" || policyVersion != e.policy || shares.TotalSupply() != e.supply ||
		!deposit_escrow.IsSolvent() || !claim_escrow.IsSolvent() || asset.BalanceOf(Address()) < e.backing {
		panic("vault: snapshot not settleable")
	}
	// After READY, unsolicited adapter donations are unpriced surplus. Sweep
	// them without changing the already frozen ratio or budget.
	if hasExposure() {
		returnStrategies(cur)
	}
	surplus := vmath.Sub(asset.BalanceOf(Address()), e.backing)
	plan := frozenPlan(e)
	phase = "SETTLING"
	if plan.BurnedShares > 0 {
		if err := shareLedger.Burn(Address(), plan.BurnedShares); err != nil {
			panic(err)
		}
	}
	pendingRedeemShares = vmath.Sub(pendingRedeemShares, plan.BurnedShares)
	if plan.MintedShares > 0 {
		if err := shareLedger.Mint(Address(), plan.MintedShares); err != nil {
			panic(err)
		}
	}
	depositClaimShares = vmath.Add(depositClaimShares, plan.MintedShares)
	if plan.ReservedAssets > 0 {
		before, receiverBefore := asset.BalanceOf(Address()), claim_escrow.Balance()
		if err := asset.RealmTeller(0, cur).Transfer(0, cur, claim_escrow.Address(), plan.ReservedAssets); err != nil {
			panic(err)
		}
		if vmath.Sub(before, asset.BalanceOf(Address())) != plan.ReservedAssets || vmath.Sub(claim_escrow.Balance(), receiverBefore) != plan.ReservedAssets {
			panic("vault: claim funding receipt mismatch")
		}
	}
	for _, result := range plan.Redemptions {
		r := getRequest(result.ID)
		if result.ReservedAssets > 0 {
			claim_escrow.RecordClaim(cross(cur), r.id, r.controller, result.ReservedAssets)
		}
		r.pending = result.RemainingShares
		r.claimAssets = vmath.Add(r.claimAssets, result.ReservedAssets)
		r.fulfilled = vmath.Add(r.fulfilled, result.BurnedShares)
		r.lastSettledEpoch = id
	}
	for _, result := range plan.Deposits {
		r := getRequest(result.ID)
		if result.AdmittedAssets > 0 {
			deposit_escrow.Admit(cross(cur), r.id, result.AdmittedAssets)
		}
		r.pending = 0
		r.refundable = vmath.Add(r.refundable, result.RefundAssets)
		r.claimShares = vmath.Add(r.claimShares, result.MintedShares)
		r.fulfilled = vmath.Add(r.fulfilled, result.AdmittedAssets)
		r.lastSettledEpoch = id
	}
	pendingAssets, fundedClaims = plan.PendingAfter, plan.ClaimsAfter
	if asset.BalanceOf(Address()) != vmath.Add(plan.BackingAfter, surplus) || shares.TotalSupply() != plan.SupplyAfter {
		panic("vault: settlement conservation failure")
	}
	e.backingAfter, e.supplyAfter, e.admitted, e.minted, e.burned, e.reserved, e.surplus = plan.BackingAfter, plan.SupplyAfter, plan.AdmittedAssets, plan.MintedShares, plan.BurnedShares, plan.ReservedAssets, surplus
	e.finalized = true
	lastRealizedBacking, checkpointHeight = plan.BackingAfter, runtime.ChainHeight()
	openNextEpoch(e)
	finish()
	chain.Emit("EpochFinalized", "epoch", decimal(id), "snapshot", e.hash, "minted", decimal(plan.MintedShares), "burned", decimal(plan.BurnedShares), "reserved", decimal(plan.ReservedAssets))
}

func openNextEpoch(e *epochRecord) {
	epoch = vmath.Add(epoch, 1)
	epochGrossOutflow, epochRiskOperations, epochSimulationProfit = 0, 0, 0
	batchIDs = nil
	epochControllers = make(map[address]bool)
	controllerCount = 0
	depositIDs, redeemIDs = make(map[address]int64), make(map[address]int64)
	for _, f := range e.requests {
		r := getRequest(f.id)
		if r.kind != "REDEEM" || r.pending == 0 {
			continue
		}
		r.epoch = epoch
		batchIDs = append(batchIDs, r.id)
		redeemIDs[r.controller] = r.id
		if !epochControllers[r.controller] {
			epochControllers[r.controller] = true
			controllerCount++
		}
	}
	openedAt = time.Now().Unix()
	cutoffAt = vmath.Add(openedAt, values.EpochSeconds)
	phase = "OPEN"
}

func GetEpochSnapshotHash(id int64) string {
	if epochs[id] == nil {
		panic("vault: unknown epoch snapshot")
	}
	return epochs[id].hash
}

func GetEpochViewJSON(id int64) string {
	e := epochs[id]
	if e == nil {
		panic("vault: unknown epoch snapshot")
	}
	return "{\"schemaVersion\":1,\"epoch\":" + number(e.id) + ",\"policyVersion\":" + number(e.policy) +
		",\"snapshotHash\":\"" + e.hash + "\",\"cutoffAt\":" + number(e.cutoff) + ",\"snapshotHeight\":" + number(e.height) +
		",\"backing\":" + number(e.backing) + ",\"supply\":" + number(e.supply) + ",\"budget\":" + number(e.budget) +
		",\"lockedShares\":" + number(e.lockedAtSnapshot) +
		",\"requestCount\":" + number(int64(len(e.requests))) + ",\"finalized\":" + strconv.FormatBool(e.finalized) +
		",\"backingAfter\":" + number(e.backingAfter) + ",\"supplyAfter\":" + number(e.supplyAfter) +
		",\"admittedAssets\":" + number(e.admitted) + ",\"mintedShares\":" + number(e.minted) +
		",\"burnedShares\":" + number(e.burned) + ",\"reservedAssets\":" + number(e.reserved) + ",\"unpricedSurplus\":" + number(e.surplus) + "}"
}

func GetEpochRequestViewJSON(id int64, index int) string {
	e := epochs[id]
	if e == nil || index < 0 || index >= len(e.requests) {
		panic("vault: invalid snapshot request index")
	}
	f := e.requests[index]
	return "{\"schemaVersion\":1,\"epoch\":" + number(id) + ",\"id\":" + number(f.id) + ",\"kind\":\"" + f.kind +
		"\",\"controller\":\"" + string(f.controller) + "\",\"original\":" + number(f.original) + ",\"pending\":" + number(f.pending) + ",\"floor\":" + number(f.floor) + "}"
}
