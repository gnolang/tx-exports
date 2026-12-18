// Market settlement for the market making router.
//
// PMHookRouter.sol settles the rebalance budget of a market, redeems the
// winning shares of its vault, and finalizes the market after resolution, so
// that no value stays in the router forever. This file keeps the three
// settlement entries and the treasury that receives the value no liquidity
// provider owns. Here settlement freezes the incentive budget (budget.gno) and
// moves no shares, and finalization is a state transition that no position can
// block (VAULT-SPEC D4).
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// See docs/PORTING.md for the adaptation.
package router

import (
	"chain"
	"chain/runtime/unsafe"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
)

// treasury is the account that receives the value of a market that no liquidity
// provider owns. The source router sends it to a constant DAO address. Here the
// account that deploys the realm is the treasury, and only the treasury names
// another account.
var treasury address

func init() {
	// Deployment and init are one transaction, so the origin caller is the
	// account that deployed the realm.
	treasury = unsafe.OriginCaller()
	chain.Emit("TreasurySet", "treasury", treasury.String())
}

// Treasury returns the configured treasury.
func Treasury() address {
	return treasury
}

// SetTreasury replaces the treasury. Only the treasury may call it, and the new
// treasury must be a canonical address (errors.RequireAddress), so that it can
// act and name another account in turn.
func SetTreasury(cur realm, to address) {
	errors.RequireAddress("treasury", to)
	if callerAddr() != treasury {
		errors.Fail(errors.Unauthorized, "caller is not the treasury")
	}
	treasury = to
	chain.Emit("TreasurySet", "treasury", to.String())
}

func requireTreasury() address {
	if treasury == (address("")) {
		errors.Fail(errors.State, "treasury is not configured")
	}
	return treasury
}

// ClampPrice bounds a probability into the valid price range.
func ClampPrice(bps int64) int64 {
	return math.ClampInt64(bps, 1, math.BPS-1)
}

// SettleRebalanceBudget freezes the incentive budget of a market that stopped
// trading: it advances both vault sides to the close and divides the budget
// into their pots (budget.gno). It moves no shares. The call that freezes the
// budget returns the amount allocated to the sides and zero pairs; when a
// withdrawal, claim, redemption, finalization or an earlier settlement already
// froze it, it returns zero and zero.
func SettleRebalanceBudget(cur realm, marketId string) (*uint256.Uint, *uint256.Uint) {
	requireBootstrapped(marketId)
	if pamm.TradingOpen(marketId) {
		errors.Fail(errors.Timing, "TIMING market is still open")
	}
	v := getVault(marketId)
	if v.budgetClock.frozen {
		return zero(), zero()
	}
	syncBudget(marketId)
	allocated := v.budgetClock.allocated.Clone()
	v.LastActivity = nowUnix()
	chain.Emit("BudgetSettled", "marketId", marketId, "distributed", allocated.String(), "sharesMerged", "0")
	return allocated, zero()
}

// redeemOwnerless redeems the winning shares that no deposit owns, floor(U / F)
// of the winning side, for the treasury. It lowers D by the shares burned and
// U by as many whole shares, so the owned inventory stays as it was. Losing
// shares cannot be redeemed, so the losing side keeps D and U.
func redeemOwnerless(cur realm, marketId string) *uint256.Uint {
	m := pamm.GetMarket(marketId)
	win := getVault(marketId).side(m.Outcome)
	n := math.Div(win.unowned, sideFine())
	if n.IsZero() {
		return zero()
	}
	burned, payout := pamm.ClaimAmount(cross(cur), marketId, math.ToInt64(n), requireTreasury())
	win.total = math.Sub(win.total, burned)
	win.unowned = math.Sub(win.unowned, math.Mul(burned, sideFine()))
	chain.Emit("VaultWinningSharesRedeemed", "marketId", marketId, "outcome", boolString(m.Outcome),
		"shares", burned.String(), "payout", payout.String())
	emitVaultSnapshot(marketId)
	return payout
}

// requireResolved aborts unless the market is resolved.
func requireResolved(marketId string) {
	if resolved, _ := pamm.ResolvedOf(marketId); !resolved {
		errors.Fail(errors.State, "STATE market is not resolved")
	}
}

// RedeemVaultWinningShares redeems the winning shares of a resolved market's
// vault that no deposit owns and pays them to the treasury. It freezes the
// budget first if nothing has. Deposits keep every share they own, so it works
// while providers remain, and a later call redeems only shares that became
// ownerless since.
func RedeemVaultWinningShares(cur realm, marketId string) *uint256.Uint {
	requireBootstrapped(marketId)
	requireResolved(marketId)
	syncBudget(marketId)
	return redeemOwnerless(cur, marketId)
}

// FinalizeMarket finalizes a resolved market and sends to the treasury what no
// one can claim: the ownerless winning shares of the vault (redeemOwnerless),
// the budget no vault side qualified for, the sale collateral of a side whose
// last deposit has left, and the part of a side's pot that remains once every
// participant has realized its part. It freezes the budget first if nothing
// has. No position blocks it: deposits, pending collateral and unrealized
// rewards stay claimable, and withdrawals keep working. A later call sends only
// what has become free since, such as the dust a final withdrawal leaves, and
// returns zero when nothing has. It returns the amount the treasury received.
func FinalizeMarket(cur realm, marketId string) *uint256.Uint {
	requireBootstrapped(marketId)
	requireResolved(marketId)
	syncBudget(marketId)
	v := getVault(marketId)
	to := requireTreasury()
	redeemed := redeemOwnerless(cur, marketId)
	unallocated := v.Budget.Clone()
	v.Budget = zero()
	dust, residual := zero(), zero()
	for _, s := range []*vaultSide{v.yes, v.no} {
		if s.deposits == 0 {
			dust = math.Add(dust, s.collateral)
			s.collateral = zero()
		}
		r := s.residual()
		s.released = math.Add(s.released, r)
		residual = math.Add(residual, r)
	}
	swept := math.Add(unallocated, math.Add(dust, residual))
	sendCoins(cur, to, swept)
	total := math.Add(redeemed, swept)
	if !v.finalized {
		v.finalized = true
		chain.Emit("MarketFinalized", "marketId", marketId, "toDAO", total.String())
	}
	if !total.IsZero() {
		chain.Emit("FinalizeSwept", "marketId", marketId, "redeemed", redeemed.String(),
			"unallocatedBudget", unallocated.String(), "saleDust", dust.String(),
			"rewardResidual", residual.String())
	}
	v.LastActivity = nowUnix()
	emitVaultSnapshot(marketId)
	return total
}

// IsFinalized reports whether FinalizeMarket has finalized a market.
func IsFinalized(marketId string) bool {
	requireBootstrapped(marketId)
	return getVault(marketId).finalized
}

// BudgetOf returns the budget of a market that is not allocated to a vault
// side: all of it until the budget is frozen at the close, and afterwards the
// part that no side qualified for.
func BudgetOf(marketId string) *uint256.Uint {
	requireBootstrapped(marketId)
	return getVault(marketId).Budget.Clone()
}
