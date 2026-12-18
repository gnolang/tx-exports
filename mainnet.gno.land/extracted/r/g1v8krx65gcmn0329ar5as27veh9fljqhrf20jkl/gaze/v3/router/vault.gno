package router

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
)

// The vault of a market has two sides, YES and NO, each a vaultSide of
// vaultside.gno. A provider's units on a side are its compounded deposit, in
// whole shares of that side; the side records it in fine units.

func (v *Vault) side(isYes bool) *vaultSide {
	if isYes {
		return v.yes
	}
	return v.no
}

func (p *Position) stake(isYes bool) *sideStake {
	if isYes {
		return p.yes
	}
	return p.no
}

// hasPosition reports whether the position holds anything in the market's
// vault: a deposit or pending collateral on either side, or share-time that can
// still earn a part of the incentive pot, including that of a deposit already
// withdrawn. While the market trades any share-time counts, since a budget
// funded later rewards it. From the close on only a nonzero reward that is not
// yet realized counts, whether or not a transaction has frozen the budget yet
// (awards).
func (p *Position) hasPosition(marketId string) bool {
	v := getVault(marketId)
	yes, no := awards(marketId, v)
	trading := pamm.TradingOpen(marketId)
	return v.yes.holds(p.yes, trading, yes) || v.no.holds(p.no, trading, no)
}

// collected reports whether the stake holds nothing more for its owner
// (VAULT-SPEC D8): no deposit, also none below one whole share, no pending
// collateral, and no share-time whose part of a pot is not realized yet. While
// the market trades any share-time still participates, since a budget funded
// later can reward it.
func (st *sideStake) collected() bool {
	return st.amount.IsZero() && st.pending.IsZero() && !st.participates()
}

// claimable returns the stake's pending collateral, the gain since its snapshot
// that it has not claimed yet, and its part of the side's award a that is not
// yet realized (awards), which is zero while the market trades. A realized
// reward is in the pending collateral and counts once.
func (v *vaultSide) claimable(st *sideStake, a sideAward) *uint256.Uint {
	return math.Add(math.Add(st.pending, v.gain(st)), v.rewardIn(st, a))
}

// PreviewVaultWithdrawal returns the YES and NO tokens a provider would
// receive for a withdrawal of units on one side: at most its compounded
// deposit in that side's token, and zero of the other token. Collateral is
// claimed separately.
func PreviewVaultWithdrawal(marketId string, user address, isYes bool, units *uint256.Uint) (*uint256.Uint, *uint256.Uint) {
	p := getPositionIfAny(marketId, user)
	if p == nil {
		errors.Fail(errors.State, "no vault position")
	}
	out := math.Min(units, getVault(marketId).side(isYes).compounded(p.stake(isYes)))
	if isYes {
		return out, zero()
	}
	return zero(), out
}

// invariantOk checks the vault books of a market. On each side P is in
// [10^27, 10^36], the deposit and participant counts match the stakes, the
// compounded deposits sum to at most owned = D * F - U, which is at most
// D * F, the scores sum to at most L, and the unrealized rewards sum to at most
// the part of the pot the side still holds.
func invariantOk(marketId string) bool {
	v := getVault(marketId)
	return sideOk(marketId, v.yes, true) && sideOk(marketId, v.no, false)
}

func sideOk(marketId string, s *vaultSide, isYes bool) bool {
	if s.product.Lt(sideMinP()) || s.product.Gt(sidePrecision()) {
		return false
	}
	sum, scores, rewards := zero(), zero(), zero()
	n, participants := 0, 0
	accountingOK := true
	// Position keys are "marketId/user", and '0' follows '/'.
	positions.Iterate(marketId+"/", marketId+"0", func(_ string, value any) bool {
		st := value.(*Position).stake(isYes)
		if st.pendingRewards != nil && st.pendingRewards.Gt(st.pending) {
			accountingOK = false
			return true
		}
		if !st.amount.IsZero() {
			n++
		}
		if st.participates() {
			participants++
		}
		sum = math.Add(sum, s.compoundedFine(st))
		scores = math.Add(scores, s.score(st))
		rewards = math.Add(rewards, s.reward(st))
		return false
	})
	return accountingOK && n == s.deposits && participants == s.participants &&
		s.unowned.Lte(math.Mul(s.total, sideFine())) && sum.Lte(s.owned()) &&
		scores.Lte(s.ownedTime) && rewards.Lte(s.budgetRemaining())
}
