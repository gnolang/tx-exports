// Liquidity management for the market making router.
//
// PMHookRouter.sol can put liquidity into the vault and the AMM in one message,
// mint a position and hand the opposite side to the vault, mint and sell the
// opposite side into the order book, and rebalance a vault whose inventory has
// drifted to one side. This file ports the first three. The rebalance is not
// ported: it would convert providers' shares at a price that no provider chose
// (VAULT-SPEC D2), so each side keeps its inventory until it sells to a buyer or
// its providers withdraw it.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// See docs/PORTING.md for the adaptation.
package router

import (
	"chain"
	"chain/runtime"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/amm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/orderbook"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/shares"
)

// ProvideLiquidity splits collateral and distributes it between the vault and the
// AMM in one message. vaultYesShares and vaultNoShares become vault positions of
// the recipient, and the shares left over become AMM liquidity, bounded by the
// two minimums. A recipient other than the caller must not hold a vault
// position yet.
func ProvideLiquidity(cur realm, marketId string, collateral int64, vaultYesShares,
	vaultNoShares, ammLpShares, minAmount0, minAmount1 int64, to address,
	deadline int64) (*uint256.Uint, *uint256.Uint, *uint256.Uint) {
	amount := math.Amount("collateral", collateral)
	vaultYes := math.Amount("vaultYesShares", vaultYesShares)
	vaultNo := math.Amount("vaultNoShares", vaultNoShares)
	lpCap := math.Amount("ammLpShares", ammLpShares)
	min0 := math.Amount("minAmount0", minAmount0)
	min1 := math.Amount("minAmount1", minAmount1)
	requirePayment(cur, amount)
	requireBootstrapped(marketId)
	requireOpen(marketId)
	if deadline != 0 && nowUnix() > deadline {
		errors.Fail(errors.Timing, "TIMING deadline passed")
	}
	caller := callerAddr()
	to = errors.ReceiverOrCaller(to, caller)
	if amount.IsZero() {
		errors.Fail(errors.Validation, "zero collateral")
	}
	if vaultYes.Gt(amount) || vaultNo.Gt(amount) {
		errors.Fail(errors.Transfer, "vault deposit exceeds the collateral")
	}
	if !vaultYes.IsZero() || !vaultNo.IsZero() {
		requireDepositReceiver(marketId, callerAddr(), to)
	}

	// Split the collateral inside the market realm, then hand each part on.
	fundPamm(cur, amount)
	pamm.Split(cross(cur), marketId, math.ToInt64(amount), thisAddr())

	vaultYesMinted := zero()
	vaultNoMinted := zero()
	if !vaultYes.IsZero() {
		vaultYesMinted = depositHeld(marketId, true, vaultYes, caller, to, "mint")
	}
	if !vaultNo.IsZero() {
		vaultNoMinted = depositHeld(marketId, false, vaultNo, caller, to, "mint")
	}

	// Offer the same cap on both sides. A skewed pool may use less of either.
	yesLeft := math.Sub(amount, vaultYes)
	noLeft := math.Sub(amount, vaultNo)
	available := math.Min(yesLeft, noLeft)
	lpAmount := available.Clone()
	if !lpCap.IsZero() && lpCap.Lt(available) {
		lpAmount = lpCap.Clone()
	}
	ammLiquidity := zero()
	usedYes, usedNo := zero(), zero()
	m := pamm.GetMarket(marketId)
	feeId := FeeIdOf(marketId)
	pamm.EnsurePool(cross(cur), marketId, feeId)
	if !lpAmount.IsZero() {
		usedYes, usedNo, ammLiquidity = amm.AddLiquidity(cross(cur), thisAddr(), m.Id, m.NoId, feeId,
			math.ToInt64(lpAmount), math.ToInt64(lpAmount), math.ToInt64(min0), math.ToInt64(min1), to)
		// AddLiquidity returns amounts in canonical pool order.
		if _, yesIs0 := poolFor(marketId); !yesIs0 {
			usedYes, usedNo = usedNo, usedYes
		}
	}

	// Whatever is left of each side returns to the recipient.
	leftYes := math.Sub(yesLeft, usedYes)
	leftNo := math.Sub(noLeft, usedNo)
	if !leftYes.IsZero() {
		shares.Move(cross(cur), thisAddr(), to, m.Id, leftYes)
	}
	if !leftNo.IsZero() {
		shares.Move(cross(cur), thisAddr(), to, m.NoId, leftNo)
	}
	// Recorded after the deposit, which may give an empty pool its first
	// liquidity.
	recordCheckpoint(marketId)
	chain.Emit("LiquidityProvided", "marketId", marketId, "user", to.String(),
		"yesVault", vaultYesMinted.String(), "noVault", vaultNoMinted.String(),
		"ammLiquidity", ammLiquidity.String(), "schemaVersion", "1", "caller", caller.String(), "recipient", to.String(), "collateral", amount.String())
	runtime.AssertOriginCall()
	return vaultYesMinted, vaultNoMinted, ammLiquidity
}

// MintAndVault splits collateral, hands the kept side to the recipient, and
// deposits the opposite side into the vault as a position of the recipient. A
// recipient other than the caller must not hold a vault position yet.
func MintAndVault(cur realm, marketId string, collateralIn int64, keepYes bool,
	to address) (*uint256.Uint, *uint256.Uint) {
	collateral := math.Amount("collateralIn", collateralIn)
	requirePayment(cur, collateral)
	caller := callerAddr()
	to = errors.ReceiverOrCaller(to, caller)
	kept, deposited := mintAndVaultFor(cur, marketId, collateral, keepYes, caller, to)
	runtime.AssertOriginCall()
	return kept, deposited
}

func mintAndVaultFor(cur realm, marketId string, collateral *uint256.Uint, keepYes bool,
	payer, to address) (*uint256.Uint, *uint256.Uint) {
	requireBootstrapped(marketId)
	requireOpen(marketId)
	recordCheckpoint(marketId)
	if collateral.IsZero() {
		errors.Fail(errors.Validation, "zero collateral")
	}
	requireDepositReceiver(marketId, payer, to)
	fundPamm(cur, collateral)
	pamm.Split(cross(cur), marketId, math.ToInt64(collateral), thisAddr())
	keepId := marketId
	if !keepYes {
		keepId = pamm.GetMarket(marketId).NoId
	}
	shares.Move(cross(cur), thisAddr(), to, keepId, collateral)
	vaultShares := depositHeld(marketId, !keepYes, collateral, payer, to, "mint")
	chain.Emit("MintAndVault", "marketId", marketId, "user", to.String(),
		"keepYes", boolString(keepYes), "shares", collateral.String(),
		"vaultShares", vaultShares.String(), "schemaVersion", "1", "caller", payer.String(), "recipient", to.String())
	return collateral, vaultShares
}

// MintAndSellOther splits collateral, hands the kept side to the recipient, and
// sells the opposite side into the order book levels at or above minPriceBps.
// Whatever the book does not take is sold through the AMM (sellHeld), and the
// call aborts when that rest has no route.
func MintAndSellOther(cur realm, marketId string, collateralIn int64, keepYes bool,
	minPriceBps int64, to address, deadline int64) (*uint256.Uint, *uint256.Uint) {
	collateral := math.Amount("collateralIn", collateralIn)
	requirePayment(cur, collateral)
	requireBootstrapped(marketId)
	requireOpen(marketId)
	recordCheckpoint(marketId)
	if deadline != 0 && nowUnix() > deadline {
		errors.Fail(errors.Timing, "TIMING deadline passed")
	}
	if collateral.IsZero() {
		errors.Fail(errors.Validation, "zero collateral")
	}
	to = errors.ReceiverOrCaller(to, callerAddr())
	fundPamm(cur, collateral)
	pamm.Split(cross(cur), marketId, math.ToInt64(collateral), thisAddr())
	keepId := marketId
	if !keepYes {
		keepId = pamm.GetMarket(marketId).NoId
	}
	shares.Move(cross(cur), thisAddr(), to, keepId, collateral)

	// The opposite side is the position the caller gives up.
	sellYes := !keepYes
	recovered := zero()
	sold := zero()
	if minPriceBps > 0 && minPriceBps < math.BPS {
		fromBook, used, _ := orderbook.SweepBids(cross(cur), marketId, sellYes,
			math.ToInt64(collateral), minPriceBps, 0, to, deadline)
		recovered = math.Add(recovered, fromBook)
		sold = math.Add(sold, used)
	}
	if sold.Lt(collateral) {
		rest := math.Sub(collateral, sold)
		ammOut, _ := sellHeld(cur, marketId, sellYes, rest, uint256.Zero(), callerAddr(), to)
		recovered = math.Add(recovered, ammOut)
	}
	chain.Emit("MintAndSellOther", "marketId", marketId, "user", to.String(),
		"keepYes", boolString(keepYes), "collateralIn", collateral.String(),
		"collateralRecovered", recovered.String(), "schemaVersion", "1", "caller", callerAddr().String(), "recipient", to.String())
	runtime.AssertOriginCall()
	return collateral, recovered
}
