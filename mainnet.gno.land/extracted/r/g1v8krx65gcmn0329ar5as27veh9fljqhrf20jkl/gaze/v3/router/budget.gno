// Incentive budget of the vault (VAULT-SPEC D6).
//
// A market's budget is allocated once, at the close, by the inventory each
// vault side held over the market's life rather than in its last block. From
// the bootstrap on, the router advances both sides before every change of
// either: over each interval a side adds its owned inventory times the seconds
// to L, and P times the seconds to its time index T, which gives every deposit
// its share-time (vaultside.gno). The first settlement, withdrawal, claim,
// redemption or finalization after the close advances the sides to the close,
// freezes L and divides the budget into one pot per side. Each provider may
// then collect floor(pot * score / L) of its side's pot, also after a full
// withdrawal. Views read the same totals up to the block time without
// advancing anything, and from the close on they show each provider's reward
// as the freeze will fix it, before any transaction has frozen the budget.
package router

import (
	"chain"
	"strconv"

	poolmath "gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/amm"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/amm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
)

// budgetState is the incentive clock of a market's vault.
type budgetState struct {
	start     int64         // the bootstrap time
	last      int64         // the time to which both sides have been advanced
	priced    bool          // the pool held both shares at the bootstrap
	baseline  *uint256.Uint // the pool's YES accumulator at the bootstrap
	frozen    bool          // the budget is allocated and no more time is added
	priceBps  int64         // the lifetime YES price of the split, set at the freeze
	allocated *uint256.Uint // the budget allocated to the sides at the freeze
}

// startBudget starts the incentive clock of a market at its bootstrap, once the
// vault and the pool exist. When the pool holds both shares, its YES
// accumulator at this moment is the baseline of the lifetime price.
func startBudget(marketId string) {
	v := getVault(marketId)
	now := nowUnix()
	poolId, _ := poolFor(marketId)
	r0, r1 := amm.Reserves(poolId)
	priced := !r0.IsZero() && !r1.IsZero()
	baseline := zero()
	if priced {
		baseline = amm.CumulativeAt(poolId)
	}
	v.budgetClock = budgetState{start: now, last: now, priced: priced, baseline: baseline, allocated: zero()}
	emitVaultSnapshot(marketId)
}

// syncBudget advances both vault sides of a market to the block time, or to
// the close once it has passed, and freezes the budget at the first call after
// the close. The router calls it before every change of a side's inventory or
// ownership, and before paying a claim after the close. Each second from the
// bootstrap to the actual close, including an early close by the resolver, is
// added once.
func syncBudget(marketId string) {
	v := getVault(marketId)
	c := &v.budgetClock
	if c.frozen {
		return
	}
	now := nowUnix()
	closeAt := pamm.GetMarket(marketId).Close
	end := math.MinInt64(now, closeAt)
	if end > c.last {
		v.yes.advance(end - c.last)
		v.no.advance(end - c.last)
		c.last = end
	}
	if now >= closeAt {
		freezeBudget(marketId, v, closeAt)
	}
	emitVaultSnapshot(marketId)
}

// freezeBudget fixes L of both sides and divides the budget between them
// (closeSplit). The part no side qualifies for stays in the budget, which
// FinalizeMarket sends to the treasury.
func freezeBudget(marketId string, v *Vault, closeAt int64) {
	c := &v.budgetClock
	c.frozen = true
	price, yesPot, noPot := closeSplit(marketId, v, closeAt, v.yes.ownedTime, v.no.ownedTime)
	c.priceBps = price
	v.yes.award(yesPot)
	v.no.award(noPot)
	c.allocated = math.Add(yesPot, noPot)
	v.Budget = math.Sub(v.Budget, c.allocated)
	chain.Emit("BudgetFrozen", "marketId", marketId, "priceBps", strconv.FormatInt(price, 10),
		"yesPot", yesPot.String(), "noPot", noPot.String(), "unallocated", v.Budget.String())
}

// closeSplit returns the lifetime price and the pots of the YES and the NO
// side that a freeze at the close gives, with yesL and noL the sides' L at the
// close: the budget divided by the sides' average owned inventory and the
// lifetime price (splitBudget).
func closeSplit(marketId string, v *Vault, closeAt int64, yesL, noL *uint256.Uint) (int64, *uint256.Uint, *uint256.Uint) {
	c := &v.budgetClock
	price := lifetimePrice(marketId, c, closeAt)
	yesPot, noPot := splitBudget(v.Budget, yesL, noL, closeAt-c.start, price)
	return price, yesPot, noPot
}

// awards returns the awards of the YES and the NO side of a market
// (sideAward): the stored ones once the budget is frozen, and from the close to
// the first freeze the ones a freeze at the block time would store, from the
// same split, L and scores. Nothing changes between the close and that freeze,
// since every change of the vault after the close freezes the budget first. It
// writes nothing. While the market trades no reward is earned yet, so both
// awards are empty.
func awards(marketId string, v *Vault) (sideAward, sideAward) {
	if v.budgetClock.frozen {
		return sideAward{pot: v.yes.pot, exposure: v.yes.ownedTime}, sideAward{pot: v.no.pot, exposure: v.no.ownedTime}
	}
	closeAt := pamm.GetMarket(marketId).Close
	if nowUnix() < closeAt {
		empty := sideAward{pot: zero(), exposure: zero()}
		return empty, empty
	}
	dt := previewSeconds(marketId, v)
	yesL, noL := v.yes.exposureAfter(dt), v.no.exposureAfter(dt)
	_, yesPot, noPot := closeSplit(marketId, v, closeAt, yesL, noL)
	return sideAward{pot: yesPot, exposure: yesL, dt: dt}, sideAward{pot: noPot, exposure: noL, dt: dt}
}

// lifetimePrice returns the lifetime YES price p of a market in basis points:
// the time average of the pool's YES probability from the bootstrap to the
// actual close, clamped to [1, 9999]. The pool's accumulator advances only
// while both reserves are nonzero, so the average needs a pool that held both
// shares from the bootstrap on. A seeded pool keeps its locked minimum
// liquidity, so neither reserve returns to zero after that. A market whose pool
// was empty at the bootstrap, or that closed at its bootstrap, gets the neutral
// 5000. The accumulator at the close does not change after the close
// (amm.CumulativeAtClose), so neither does p.
func lifetimePrice(marketId string, c *budgetState, closeAt int64) int64 {
	if !c.priced || closeAt <= c.start {
		return 5000
	}
	poolId, _ := poolFor(marketId)
	return ClampPrice(poolmath.TwapBetween(c.baseline, amm.CumulativeAtClose(poolId), c.start, closeAt))
}

// splitBudget divides a budget b between the YES and the NO side. h is the
// seconds from the bootstrap to the close and p the lifetime YES price. A side
// qualifies when its average owned inventory A = floor(L / h) is at least 10^18
// fine units; with h = 0 neither does. When both qualify the YES side gets
// floor(b * A_yes * p / (A_yes * p + A_no * (10000 - p))) and the NO side the
// rest, and a sole qualifying side gets all of b. The averages are taken before
// the weights, so no product of L and a weight is formed.
func splitBudget(b, yesL, noL *uint256.Uint, h, p int64) (*uint256.Uint, *uint256.Uint) {
	if h <= 0 {
		return zero(), zero()
	}
	yesA := math.Div(yesL, math.I64(h))
	noA := math.Div(noL, math.I64(h))
	yesOk, noOk := yesA.Gte(sideMinOwned()), noA.Gte(sideMinOwned())
	switch {
	case yesOk && noOk:
		yesWeight := math.Mul(yesA, math.I64(p))
		noWeight := math.Mul(noA, math.I64(math.BPS-p))
		yesPot := math.MulDiv(b, yesWeight, math.Add(yesWeight, noWeight))
		return yesPot, math.Sub(b, yesPot)
	case yesOk:
		return b.Clone(), zero()
	case noOk:
		return zero(), b.Clone()
	}
	return zero(), zero()
}

// previewSeconds returns the seconds a sync of the market would add now.
func previewSeconds(marketId string, v *Vault) int64 {
	c := &v.budgetClock
	if c.frozen {
		return 0
	}
	end := math.MinInt64(nowUnix(), pamm.GetMarket(marketId).Close)
	if end <= c.last {
		return 0
	}
	return end - c.last
}

// IncentiveState returns the stored allocation of a market's incentive
// budget: whether it is frozen, the lifetime YES price of the split in basis
// points (0 before the freeze), the pots of the YES and the NO side, and the
// budget allocated to neither side. Before the freeze that is the whole budget;
// after it, the part no side qualified for, which FinalizeMarket sends to the
// treasury. After the close the first SettleRebalanceBudget, withdrawal, claim,
// redemption or finalization freezes the budget. Until then this view keeps
// showing the unfrozen budget, while RewardOf and the position views already
// show each provider's reward as that freeze will fix it.
func IncentiveState(marketId string) (bool, int64, *uint256.Uint, *uint256.Uint, *uint256.Uint) {
	requireBootstrapped(marketId)
	v := getVault(marketId)
	c := &v.budgetClock
	return c.frozen, c.priceBps, v.yes.pot.Clone(), v.no.pot.Clone(), v.Budget.Clone()
}

// ExposureOf returns L of the YES and the NO side of a market: the owned
// inventory times the seconds it held, from the bootstrap to the block time or
// to the close once it has passed, in fine-unit seconds (10^-36 share times a
// second). It reads the vault without advancing it.
func ExposureOf(marketId string) (*uint256.Uint, *uint256.Uint) {
	requireBootstrapped(marketId)
	v := getVault(marketId)
	dt := previewSeconds(marketId, v)
	return v.yes.exposureAfter(dt), v.no.exposureAfter(dt)
}

// ScoreOf returns a provider's share-time on the YES and the NO side over the
// market's life, up to the block time or to the close once it has passed, in
// fine-unit seconds. It includes deposits already withdrawn, and it reads the
// vault without advancing it. Once the owner's last withdrawal or claim has
// removed the position (removeCollected) it reads zero; the removal event
// carries the final scores.
func ScoreOf(marketId string, user address) (*uint256.Uint, *uint256.Uint) {
	requireBootstrapped(marketId)
	p := getPositionIfAny(marketId, user)
	if p == nil {
		return zero(), zero()
	}
	v := getVault(marketId)
	dt := previewSeconds(marketId, v)
	return v.yes.scoreAfter(p.yes, dt), v.no.scoreAfter(p.no, dt)
}

// RewardOf returns a provider's part of the YES and the NO pot that is not yet
// in its pending collateral. It is zero while the market trades. From the
// close on it is the part the budget's freeze fixes, also before any
// transaction has frozen it (awards), and it is zero again once the part is
// realized into pending collateral.
func RewardOf(marketId string, user address) (*uint256.Uint, *uint256.Uint) {
	requireBootstrapped(marketId)
	p := getPositionIfAny(marketId, user)
	if p == nil {
		return zero(), zero()
	}
	v := getVault(marketId)
	yes, no := awards(marketId, v)
	return v.yes.rewardIn(p.yes, yes), v.no.rewardIn(p.no, no)
}

// HasUnrealizedReward reports whether a provider still has a part of the
// market's incentive pot to account for once trading has ended: a stake on
// either side with a deposit or share-time whose part is not realized yet,
// also when that part is zero (VAULT-SPEC D8). A claim realizes it, and so
// does a withdrawal on that side. It works from the close on, also before any
// transaction has frozen the budget, and it is false while the market trades,
// for an account without a position and once both parts are realized. It says
// nothing about the amount or the cooldown, leaves GetUserActivePositions and
// the claimable amounts as they are, and writes nothing.
func HasUnrealizedReward(marketId string, user address) bool {
	requireBootstrapped(marketId)
	if pamm.TradingOpen(marketId) {
		return false
	}
	p := getPositionIfAny(marketId, user)
	return p != nil && (p.yes.participates() || p.no.participates())
}
