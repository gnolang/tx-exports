package pamm

import (
	"chain/runtime"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/shares"
)

// Split locks collateral and mints a YES and a NO share per unit. The caller
// pays the collateral as takePayment describes.
func Split(cur realm, marketId string, collateralIn int64, to address) (*uint256.Uint, *uint256.Uint) {
	collateral := math.Amount("collateralIn", collateralIn)
	requireReceiver(cur, to)
	m := getMarket(marketId)
	if m.Resolved || nowUnix() >= m.Close {
		errors.Fail(errors.State, "market closed")
	}
	if collateral.IsZero() {
		errors.Fail(errors.Validation, "amount is zero")
	}
	userPaid := takePayment(cur, collateral)
	requireBacked(cur, m.Collateral, collateral)

	m.CollateralLocked = math.Add(m.CollateralLocked, collateral)
	shares.Mint(cross(cur), to, m.Id, collateral)
	shares.Mint(cross(cur), to, m.NoId, collateral)
	recordUser(to, m.Id)
	emitPammEvent("Split", to, "to", to.String(), "marketId", marketId,
		"shares", collateral.String(), "used", collateral.String())
	if userPaid {
		runtime.AssertOriginCall()
	}
	return collateral.Clone(), collateral.Clone()
}

// splitToSelf is the internal variant that mints to the realm, used by the buy
// and liquidity helpers so that the next leg can spend the shares at once. The
// entry point checks the market and the amount and takes the payment first.
func splitToSelf(cur realm, m *Market, collateral *uint256.Uint) *uint256.Uint {
	requireBacked(cur, m.Collateral, collateral)
	m.CollateralLocked = math.Add(m.CollateralLocked, collateral)
	shares.Mint(cross(cur), thisAddr(), m.Id, collateral)
	shares.Mint(cross(cur), thisAddr(), m.NoId, collateral)
	return collateral.Clone()
}

// Merge burns a YES and a NO pair and returns the collateral.
func Merge(cur realm, marketId string, sharesIn int64, to address) (*uint256.Uint, *uint256.Uint) {
	amount := math.Amount("sharesIn", sharesIn)
	if amount.IsZero() {
		errors.Fail(errors.Validation, "amount is zero")
	}
	requireReceiver(cur, to)
	m := getMarket(marketId)
	if m.Resolved {
		errors.Fail(errors.State, "market closed")
	}
	caller := callerAddr()
	yesBal := shares.BalanceOf(caller, m.Id)
	noBal := shares.BalanceOf(caller, m.NoId)

	merged := amount
	if yesBal.Lt(merged) {
		merged = yesBal
	}
	if noBal.Lt(merged) {
		merged = noBal
	}
	if merged.IsZero() {
		errors.Fail(errors.Validation, "amount is zero")
	}

	shares.Burn(cross(cur), caller, m.Id, merged)
	shares.Burn(cross(cur), caller, m.NoId, merged)
	m.CollateralLocked = math.Sub(m.CollateralLocked, merged)
	sendCoins(cur, to, m.Collateral, merged)
	emitPammEvent("Merged", to, "to", to.String(), "marketId", marketId,
		"merged", merged.String(), "collateralOut", merged.String())
	return merged, merged.Clone()
}

// Claim redeems the caller's entire winning balance.
func Claim(cur realm, marketId string, to address) (*uint256.Uint, *uint256.Uint) {
	return claimSingle(cur, marketId, nil, to)
}

// ClaimAmount redeems exactly amount winning shares. A realm holding shares
// for several providers can settle one position without disturbing the rest.
func ClaimAmount(cur realm, marketId string, amount int64, to address) (*uint256.Uint, *uint256.Uint) {
	units := math.Amount("amount", amount)
	if units.IsZero() {
		errors.Fail(errors.Validation, "amount is zero")
	}
	return claimSingle(cur, marketId, units, to)
}

func claimSingle(cur realm, marketId string, amount *uint256.Uint, to address) (*uint256.Uint, *uint256.Uint) {
	requireReceiver(cur, to)
	m := getMarket(marketId)
	if !m.Resolved {
		errors.Fail(errors.State, "market not resolved")
	}
	sharesOut, payout := claimCore(cur, m, amount, to)
	if sharesOut.IsZero() {
		errors.Fail(errors.Validation, "amount is zero")
	}
	return sharesOut, payout
}

// ClaimMany claims from several markets and skips those without winnings.
func ClaimMany(cur realm, marketIds []string, to address) *uint256.Uint {
	requireReceiver(cur, to)
	total := uint256.Zero()
	for _, marketId := range marketIds {
		if !markets.Has(marketId) {
			continue
		}
		m := getMarket(marketId)
		if !m.Resolved {
			continue
		}
		_, payout := claimCore(cur, m, nil, to)
		total = math.Add(total, payout)
	}
	if total.IsZero() {
		errors.Fail(errors.Validation, "amount is zero")
	}
	return total
}

// A nil amount redeems the full balance and lets ClaimMany skip empty accounts.
func claimCore(cur realm, m *Market, amount *uint256.Uint, to address) (*uint256.Uint, *uint256.Uint) {
	caller := callerAddr()
	winId := m.NoId
	if m.Outcome {
		winId = m.Id
	}
	userShares := shares.BalanceOf(caller, winId)
	if amount != nil {
		if userShares.Lt(amount) {
			errors.Fail(errors.Transfer, "insufficient winning shares")
		}
		userShares = amount.Clone()
	}
	if userShares.IsZero() {
		return uint256.Zero(), uint256.Zero()
	}
	gross := userShares.Clone()
	payout, fee := ApplyFeeBps(gross, ResolverFeeBps(m.Resolver))

	shares.Burn(cross(cur), caller, winId, userShares)
	m.CollateralLocked = math.Sub(m.CollateralLocked, gross)
	if !fee.IsZero() {
		sendCoins(cur, m.Resolver, m.Collateral, fee)
	}
	sendCoins(cur, to, m.Collateral, payout)
	emitPammEvent("Claimed", to, "to", to.String(), "marketId", m.Id,
		"shares", userShares.String(), "payout", payout.String(),
		"isYes", boolString(m.Outcome), "tokenId", winId, "grossRaw", gross.String(), "feeRaw", fee.String())
	return userShares, payout
}

// recordUser indexes markets by holder so that the render path can list them
// without scanning every market.
func recordUser(user address, marketId string) {
	if userMarkets == nil {
		userMarkets = avl.NewTree()
	}
	userMarkets.Set(user.String()+"/"+marketId, true)
}

// UserMarkets returns up to limit market ids in which the user has a position.
func UserMarkets(user address, limit int) []string {
	if userMarkets == nil {
		return nil
	}
	prefix := user.String() + "/"
	out := []string{}
	userMarkets.Iterate(prefix, prefix+"\xff", func(key string, value any) bool {
		out = append(out, key[len(prefix):])
		return len(out) >= limit
	})
	return out
}
