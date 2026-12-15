// Orderbook routing for the market making router.
//
// MasterRouter.sol serves buy and sell orders from a pooled orderbook before it
// hands the remainder to the vault, the AMM, and the mint path. In this port the
// book is its own realm, r/gaze/orderbook, so the router treats it as one more
// venue: a sweep takes the best price levels, the unspent collateral comes back
// to the router, and the rest of the order runs through the vault and the AMM.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// See docs/PORTING.md for the adaptation.
package router

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/errors"
	"chain"
	"chain/banker"
	"chain/runtime"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/orderbook"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/shares"
)

// orderbookAddr returns the address of the orderbook realm.
func orderbookAddr() address {
	return chain.PackageAddress("gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/orderbook")
}

// BuyWithSweep buys through the orderbook levels first and routes the remainder
// through the vault, the AMM, and the mint path.
//
// It returns the total shares bought, the shares that came from the book, the
// number of price levels touched, and the venues that filled the order.
func BuyWithSweep(cur realm, marketId string, buyYes bool, collateralIn, minSharesOut int64,
	maxPriceBps int64, to address, deadline int64) (*uint256.Uint, *uint256.Uint, int, string) {
	collateral := math.Amount("collateralIn", collateralIn)
	minShares := math.Amount("minSharesOut", minSharesOut)
	requirePayment(cur, collateral)
	requireBootstrapped(marketId)
	requireOpen(marketId)
	recordCheckpoint(marketId)
	if collateral.IsZero() {
		errors.Fail(errors.Validation, "zero collateral")
	}
	to = errors.ReceiverOrCaller(to, callerAddr())
	if deadline != 0 && nowUnix() > deadline {
		errors.Fail(errors.Timing, "deadline passed")
	}

	poolShares := zero()
	levels := 0
	remaining := collateral.Clone()
	bookRouted := false

	if maxPriceBps > 0 && maxPriceBps < math.BPS {
		// The book takes the collateral envelope and returns what the levels did
		// not use. A ceiling of zero or of the full price scale skips the book,
		// which is the same convention as buyWithSweep in the source contract.
		n := math.ToInt64(collateral)
		if selfCoin() < n {
			errors.Fail(errors.Transfer, "router balance below the sweep size")
		}
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(thisAddr(), orderbookAddr(),
			chain.NewCoins(chain.NewCoin(Denom, n)))
		filled, used, touched := orderbook.SweepAsks(cross(cur), marketId, buyYes, n,
			maxPriceBps, 0, to, thisAddr(), deadline)
		poolShares = filled
		levels = touched
		remaining = math.Sub(collateral, used)
		bookRouted = true
	}

	restShares := zero()
	source := "orderbook"
	if !remaining.IsZero() {
		restShares, source = buyWithCollateral(cur, marketId, buyYes, remaining, uint256.Zero(), callerAddr(), to)
	} else if !bookRouted {
		errors.Fail(errors.State, "order has no venue")
	}

	total := math.Add(poolShares, restShares)
	if total.Lt(minShares) {
		errors.Fail(errors.Slippage, "insufficient output")
	}
	if !poolShares.IsZero() {
		source = "orderbook"
		if !restShares.IsZero() {
			source = "mult"
		}
	}
	runtime.AssertOriginCall()
	return total, poolShares, levels, source
}

// SellWithSweep sells into the orderbook bid levels first and sells the
// remainder through the AMM and the merge solver (sellHeld), which aborts the
// call when the remainder has no route.
//
// It returns the total collateral received, the collateral that came from the
// book, the number of price levels touched, and the venues that filled the order.
func SellWithSweep(cur realm, marketId string, sellYes bool, sharesIn, minOut int64,
	minPriceBps int64, to address, deadline int64) (*uint256.Uint, *uint256.Uint, int, string) {
	shareAmount := math.Amount("sharesIn", sharesIn)
	minimum := math.Amount("minOut", minOut)
	requireBootstrapped(marketId)
	requireOpen(marketId)
	recordCheckpoint(marketId)
	if shareAmount.IsZero() {
		errors.Fail(errors.Validation, "zero shares")
	}
	to = errors.ReceiverOrCaller(to, callerAddr())
	if deadline != 0 && nowUnix() > deadline {
		errors.Fail(errors.Timing, "deadline passed")
	}

	// Move the position into the router first. The book takes only the shares it
	// consumes, so the rest stays here for the other venues.
	caller := callerAddr()
	sellId := marketId
	if !sellYes {
		sellId = pamm.GetMarket(marketId).NoId
	}
	shares.Move(cross(cur), caller, thisAddr(), sellId, shareAmount)

	poolCollateral := zero()
	levels := 0
	remaining := shareAmount.Clone()
	bookRouted := false

	if minPriceBps > 0 && minPriceBps < math.BPS {
		got, used, touched := orderbook.SweepBids(cross(cur), marketId, sellYes,
			math.ToInt64(shareAmount), minPriceBps, 0, to, deadline)
		poolCollateral = got
		levels = touched
		remaining = math.Sub(shareAmount, used)
		bookRouted = true
	}

	rest := zero()
	source := "orderbook"
	if !remaining.IsZero() {
		rest, source = sellHeld(cur, marketId, sellYes, remaining, uint256.Zero(), caller, to)
	} else if !bookRouted {
		errors.Fail(errors.State, "order has no venue")
	}

	total := math.Add(poolCollateral, rest)
	if total.Lt(minimum) {
		errors.Fail(errors.Slippage, "insufficient output")
	}
	if !poolCollateral.IsZero() {
		if !rest.IsZero() {
			return total, poolCollateral, levels, "mult"
		}
		return total, poolCollateral, levels, "orderbook"
	}
	return total, poolCollateral, levels, source
}
