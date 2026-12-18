package orderbook

import (
	"chain/runtime"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/shares"
)

// SweepAsks fills a buy order by walking the ask levels from the cheapest price
// upward, up to the price ceiling of the caller. collateralIn is the spending
// ceiling: a user sends exactly that amount with the call, and a deployment
// realm transfers it in first. Whatever the levels do not consume is returned
// to refundTo, which defaults to the caller.
//
// It returns the shares bought, the collateral spent, and the number of levels
// that were touched, which is the pool part of buyWithSweep in the source
// contract. The caller routes the unspent collateral through its other venues.
func SweepAsks(cur realm, marketId string, isYes bool, collateralIn int64,
	maxPriceBps int64, minSharesOut int64, to address, refundTo address,
	deadline int64) (*uint256.Uint, *uint256.Uint, int) {
	collateral := math.Amount("collateralIn", collateralIn)
	minShares := math.Amount("minSharesOut", minSharesOut)
	to = errors.ReceiverOrCaller(to, callerAddr())
	refundTo = errors.ReceiverOrCaller(refundTo, callerAddr())
	requireDeadline(deadline)
	requireOpen(marketId)
	if collateral.IsZero() {
		errors.Fail(errors.Validation, "collateral is zero")
	}
	userPaid := requireCollateral(collateral)

	remaining := collateral.Clone()
	sharesOut := zero()
	levelsFilled := 0
	if maxPriceBps > 0 && maxPriceBps < Bps {
		for _, level := range SweepAskLevels(marketId, isYes, maxPriceBps) {
			if remaining.IsZero() {
				break
			}
			// Levels arrive cheapest first, so the first level above the ceiling
			// ends the sweep.
			if level.PriceBps > maxPriceBps {
				break
			}
			p := existingAskPool(marketId, isYes, level.PriceBps)
			if p == nil || p.Account.Inventory.IsZero() {
				continue
			}
			toBuy, cost, credit := askLot(p.Account.Inventory, remaining, level.PriceBps, p.Account.Remainder)
			if toBuy.IsZero() {
				continue
			}
			fillAsk(p, toBuy, cost, credit)
			sharesOut = math.Add(sharesOut, toBuy)
			remaining = math.Sub(remaining, cost)
			levelsFilled++
			emitBookEvent("AskFilled", isYes, false, AskPoolId(marketId, isYes, level.PriceBps), to,
				"marketId", marketId, "user", callerAddr().String(), "priceBps",
				math.FormatI64(level.PriceBps), "shares", toBuy.String(), "collateral", cost.String())
		}
	}

	if !sharesOut.IsZero() {
		shares.Move(cross(cur), thisAddr(), to, tokenId(marketId, isYes), sharesOut)
	}
	if !remaining.IsZero() {
		sendCoins(cur, refundTo, remaining)
	}
	if !minShares.IsZero() && sharesOut.Lt(minShares) {
		errors.Fail(errors.State, "insufficient shares from the book")
	}
	requireBacked(marketId)
	if userPaid {
		runtime.AssertOriginCall()
	}
	return sharesOut, math.Sub(collateral, remaining), levelsFilled
}

// SweepBids fills a sell order by walking the bid levels from the highest price
// downward, down to the price floor of the caller. The orderbook takes only the
// shares that the levels consume, so the caller keeps the rest of its position
// for its other venues.
func SweepBids(cur realm, marketId string, isYes bool, sharesIn int64,
	minPriceBps int64, minCollateralOut int64, to address,
	deadline int64) (*uint256.Uint, *uint256.Uint, int) {
	amount := math.Amount("sharesIn", sharesIn)
	minCollateral := math.Amount("minCollateralOut", minCollateralOut)
	to = errors.ReceiverOrCaller(to, callerAddr())
	requireDeadline(deadline)
	requireOpen(marketId)
	if amount.IsZero() {
		errors.Fail(errors.Validation, "shares are zero")
	}

	remaining := amount.Clone()
	collateralOut := zero()
	levelsFilled := 0
	if minPriceBps > 0 && minPriceBps < Bps {
		for _, level := range SweepBidLevels(marketId, isYes, minPriceBps) {
			if remaining.IsZero() {
				break
			}
			// Levels arrive at the highest price first, so the first level below
			// the floor ends the sweep.
			if level.PriceBps < minPriceBps {
				break
			}
			p := existingBidPool(marketId, isYes, level.PriceBps)
			if p == nil || p.Account.Inventory.IsZero() {
				continue
			}
			toSell, toReceive, unpaid := bidLot(p.Account.Inventory, remaining, level.PriceBps, p.Account.Remainder)
			if toSell.IsZero() {
				continue
			}
			fillBid(p, toSell, toReceive, unpaid)
			collateralOut = math.Add(collateralOut, toReceive)
			remaining = math.Sub(remaining, toSell)
			levelsFilled++
			emitBookEvent("BidFilled", isYes, true, BidPoolId(marketId, isYes, level.PriceBps), to,
				"marketId", marketId, "user", callerAddr().String(), "priceBps",
				math.FormatI64(level.PriceBps), "shares", toSell.String(),
				"collateral", toReceive.String())
		}
	}

	sharesUsed := math.Sub(amount, remaining)
	if !sharesUsed.IsZero() {
		shares.Move(cross(cur), callerAddr(), thisAddr(), tokenId(marketId, isYes), sharesUsed)
	}
	if !collateralOut.IsZero() {
		sendCoins(cur, to, collateralOut)
	}
	if !minCollateral.IsZero() && collateralOut.Lt(minCollateral) {
		errors.Fail(errors.State, "insufficient collateral from the book")
	}
	requireBacked(marketId)
	return collateralOut, sharesUsed, levelsFilled
}
