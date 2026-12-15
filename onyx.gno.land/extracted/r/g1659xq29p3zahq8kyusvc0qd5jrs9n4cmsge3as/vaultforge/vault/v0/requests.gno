package vault

import (
	"chain"

	vmath "gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/math/v0"
	"gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/values/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/deposit_escrow/v0"
)

func RequestDeposit(cur realm, amount, minShares int64) int64 {
	begin()
	requireAdmission()
	if amount < values.MinimumDeposit || minShares < 0 {
		panic("vault: invalid deposit amount or floor")
	}
	controller := cur.Previous().Address()
	var r *request
	if id := depositIDs[controller]; id != 0 {
		r = getRequest(id)
		if r.cancelled {
			panic("vault: cancelled request; wait for next epoch")
		}
	} else {
		r = newRequest(controller, "DEPOSIT")
		depositIDs[controller] = r.id
	}
	newPending, newFloor := vmath.Add(r.pending, amount), vmath.Add(r.floor, minShares)
	newOriginal, newTotal := vmath.Add(r.original, amount), vmath.Add(pendingAssets, amount)
	before := asset.BalanceOf(deposit_escrow.Address())
	if err := asset.RealmTeller(0, cur).TransferFrom(0, cur, controller, deposit_escrow.Address(), amount); err != nil {
		panic(err)
	}
	if vmath.Sub(asset.BalanceOf(deposit_escrow.Address()), before) != amount {
		panic("vault: deposit receipt mismatch")
	}
	deposit_escrow.RecordDeposit(cross(cur), r.id, controller, amount)
	r.pending, r.floor, r.original, pendingAssets = newPending, newFloor, newOriginal, newTotal
	finish()
	chain.Emit("DepositRequested", "id", decimal(r.id), "epoch", decimal(epoch), "controller", string(controller), "amount", decimal(amount))
	return r.id
}

func RequestRedeem(cur realm, amount, minAssets int64) int64 {
	begin()
	requireAdmission()
	if amount < values.MinimumRedeem || minAssets < 0 {
		panic("vault: invalid redeem amount or floor")
	}
	controller := cur.Previous().Address()
	var r *request
	if id := redeemIDs[controller]; id != 0 {
		r = getRequest(id)
		if r.cancelled {
			panic("vault: cancelled request; wait for next epoch")
		}
	} else {
		r = newRequest(controller, "REDEEM")
		redeemIDs[controller] = r.id
	}
	newOriginal, newFloor := aggregateRedeemFloor(r.original, r.floor, amount, minAssets)
	if err := shareLedger.Transfer(controller, Address(), amount); err != nil {
		panic(err)
	}
	r.pending = vmath.Add(r.pending, amount)
	r.original, r.floor = newOriginal, newFloor
	pendingRedeemShares = vmath.Add(pendingRedeemShares, amount)
	finish()
	chain.Emit("RedeemRequested", "id", decimal(r.id), "epoch", decimal(epoch), "controller", string(controller), "shares", decimal(amount))
	return r.id
}

func aggregateRedeemFloor(original, previousFloor, amount, minAssets int64) (int64, int64) {
	newOriginal := vmath.Add(original, amount)
	newFloor := minAssets
	if original != 0 {
		// Aggregation preserves the stronger per-share floor, including the
		// original denominator of a rolled remainder.
		if vmath.ProductGTE(previousFloor, amount, minAssets, original) {
			newFloor = vmath.MulDivCeil(previousFloor, newOriginal, original)
		} else {
			newFloor = vmath.MulDivCeil(minAssets, newOriginal, amount)
		}
	}
	return newOriginal, newFloor
}

func LowerFloor(cur realm, id, floor int64) {
	begin()
	requireOpen()
	r := controlled(cur, id)
	if r.epoch != epoch || r.pending == 0 || floor < 0 || floor > r.floor {
		panic("vault: invalid floor change")
	}
	r.floor = floor
	finish()
	chain.Emit("RequestFloorLowered", "id", decimal(id), "floor", decimal(floor))
}

func CancelRequest(cur realm, id int64) {
	begin()
	requireInitialized()
	if phase != "INSOLVENT" && phase != "RECOVERY" {
		requireOpen()
	}
	r := controlled(cur, id)
	if r.epoch != epoch {
		panic("vault: request belongs to another epoch")
	}
	if r.pending == 0 {
		finish()
		return
	}
	amount := r.pending
	r.pending, r.cancelled = 0, true
	if r.kind == "DEPOSIT" {
		r.refundable = vmath.Add(r.refundable, amount)
	} else {
		pendingRedeemShares = vmath.Sub(pendingRedeemShares, amount)
		if err := shareLedger.Transfer(Address(), r.controller, amount); err != nil {
			panic(err)
		}
	}
	finish()
	chain.Emit("RequestCancelled", "id", decimal(id), "amount", decimal(amount))
}

func ClaimRefund(cur realm, id int64) int64 {
	begin()
	requireInitialized()
	r := controlled(cur, id)
	if r.kind != "DEPOSIT" {
		panic("vault: not a deposit")
	}
	// An unpriced deposit remains its owner's asset in recovery. No failed
	// price or admin haircut can convert it into active capital.
	if (phase == "INSOLVENT" || phase == "RECOVERY") && r.pending > 0 {
		r.refundable = vmath.Add(r.refundable, r.pending)
		r.pending, r.cancelled = 0, true
	}
	amount := r.refundable
	if amount == 0 {
		finish()
		return 0
	}
	r.refundable = 0
	r.refunded = vmath.Add(r.refunded, amount)
	pendingAssets = vmath.Sub(pendingAssets, amount)
	deposit_escrow.Refund(cross(cur), r.id, amount)
	finish()
	chain.Emit("DepositRefunded", "id", decimal(id), "amount", decimal(amount))
	return amount
}
