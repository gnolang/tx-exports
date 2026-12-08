package banknote

import (
	"errors"
	"math/bits"
)

// QuoteResult captures exact integer payouts for redeeming units at a block height.
// Before expiry, HolderPayout + CommonsShare == GrossBacking holds with zero dust.
type QuoteResult struct {
	GrossBacking int64
	HolderPayout int64
	CommonsShare int64
	Expired      bool
	RateBps      int64
}

// ReclaimResult captures exact post-expiry settlement of a sub-realm vault.
// Invariant: CommonsPayout + IssuerPayout == actualVault.
type ReclaimResult struct {
	RemainingBacking    int64
	ExpiredCommonsShare int64
	CommonsPayout       int64
	IssuerPayout        int64
	ExcessDonation      int64
}

// mulDivInt64 computes floor((a * b) / d) using 128-bit intermediate arithmetic
// via math/bits so intermediate products never overflow int64.
// Caller ensures a >= 0, b >= 0, d > 0 and quotient fits in int64.
func mulDivInt64(a, b, d int64) int64 {
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	quo, _ := bits.Div64(hi, lo, uint64(d))
	return int64(quo)
}

// Quote computes the exact holder payout and commons share for redeeming units
// of spec at block height.
func Quote(spec Spec, units int64, height int64) (QuoteResult, error) {
	if err := spec.Validate(); err != nil {
		return QuoteResult{}, err
	}
	if units <= 0 {
		return QuoteResult{}, errors.New("units must be positive")
	}
	if units > maxSafeInt/spec.BackingPerUnit {
		return QuoteResult{}, errors.New("units * backing per unit overflows int64")
	}
	gross := units * spec.BackingPerUnit

	if spec.IsExpired(height) {
		return QuoteResult{
			GrossBacking: gross,
			HolderPayout: 0,
			CommonsShare: 0,
			Expired:      true,
			RateBps:      0,
		}, nil
	}

	switch spec.Mode {
	case ModeExpiring, ModeCoFunded:
		return QuoteResult{
			GrossBacking: gross,
			HolderPayout: gross,
			CommonsShare: 0,
			Expired:      false,
			RateBps:      BpsScale,
		}, nil

	case ModeDemurrage:
		if height <= spec.StartHeight {
			return QuoteResult{
				GrossBacking: gross,
				HolderPayout: gross,
				CommonsShare: 0,
				Expired:      false,
				RateBps:      BpsScale,
			}, nil
		}
		elapsed := height - spec.StartHeight
		duration := spec.ExpiryHeight - spec.StartHeight
		decayRange := BpsScale - spec.FloorBps
		decayedBps := mulDivInt64(decayRange, elapsed, duration)
		rateBps := BpsScale - decayedBps
		if rateBps < spec.FloorBps {
			rateBps = spec.FloorBps
		}
		holder := mulDivInt64(gross, rateBps, BpsScale)
		commons := gross - holder
		return QuoteResult{
			GrossBacking: gross,
			HolderPayout: holder,
			CommonsShare: commons,
			Expired:      false,
			RateBps:      rateBps,
		}, nil
	default:
		return QuoteResult{}, errors.New("unsupported mode")
	}
}

// CoFundSplit returns the exact per-mint split between user payment and sponsor
// match for units of a ModeCoFunded series.
// Invariant: userCost + sponsorCost == grossBacking.
func CoFundSplit(spec Spec, units int64) (userCost, sponsorCost, grossBacking int64, err error) {
	if err := spec.Validate(); err != nil {
		return 0, 0, 0, err
	}
	if spec.Mode != ModeCoFunded {
		return 0, 0, 0, errors.New("co-fund split is only valid for cofunded mode")
	}
	if units <= 0 {
		return 0, 0, 0, errors.New("units must be positive")
	}
	if units > maxSafeInt/spec.BackingPerUnit {
		return 0, 0, 0, errors.New("units * backing per unit overflows int64")
	}
	unitSponsor := mulDivInt64(spec.BackingPerUnit, spec.MatchBps, BpsScale)
	unitUser := spec.BackingPerUnit - unitSponsor
	return units * unitUser, units * unitSponsor, units * spec.BackingPerUnit, nil
}

// CoFundUnitsForPayment converts an exact ugnot deposit from a user into the
// minted units and required sponsor match for a ModeCoFunded series.
// Rejects non-multiples so zero change or dust is ever retained.
func CoFundUnitsForPayment(spec Spec, userPaid int64) (units, sponsorMatch, grossBacking int64, err error) {
	unitUser, unitSponsor, _, err := CoFundSplit(spec, 1)
	if err != nil {
		return 0, 0, 0, err
	}
	if userPaid <= 0 {
		return 0, 0, 0, errors.New("payment must be positive")
	}
	if userPaid%unitUser != 0 {
		return 0, 0, 0, errors.New("payment must be an exact multiple of user share per unit")
	}
	units = userPaid / unitUser
	if units > maxSafeInt/spec.BackingPerUnit {
		return 0, 0, 0, errors.New("minted backing overflows int64")
	}
	return units, units * unitSponsor, units * spec.BackingPerUnit, nil
}

// ReclaimSplit computes exact post-expiry settlement between the Commons Vault
// and the series issuer.
//
// For ModeDemurrage, the decayed portion (10000 - FloorBps) of all unredeemed
// supply belongs to the Commons Vault so an issuer cannot capture accrued
// demurrage by waiting for expiry. Any direct third-party ugnot donations sent
// to the sub-realm vault above required reserves are surfaced in ExcessDonation
// and swept to the issuer so no ugnot is stranded permanently.
func ReclaimSplit(spec Spec, remainingSupply, pendingCommons, matchPool, actualVault int64) (ReclaimResult, error) {
	if err := spec.Validate(); err != nil {
		return ReclaimResult{}, err
	}
	if spec.ExpiryHeight == 0 {
		return ReclaimResult{}, errors.New("series has no expiry height")
	}
	if remainingSupply < 0 || pendingCommons < 0 || matchPool < 0 || actualVault < 0 {
		return ReclaimResult{}, errors.New("accounting inputs must be non-negative")
	}
	if remainingSupply > maxSafeInt/spec.BackingPerUnit {
		return ReclaimResult{}, errors.New("remaining supply * backing per unit overflows int64")
	}
	remainingBacking := remainingSupply * spec.BackingPerUnit

	var expiredCommons int64
	if spec.Mode == ModeDemurrage && remainingBacking > 0 {
		issuerShare := mulDivInt64(remainingBacking, spec.FloorBps, BpsScale)
		expiredCommons = remainingBacking - issuerShare
	}

	required := remainingBacking + pendingCommons + matchPool
	var excess int64
	if actualVault > required {
		excess = actualVault - required
	}

	commonsPayout := pendingCommons + expiredCommons
	if commonsPayout > actualVault {
		commonsPayout = actualVault
	}
	issuerPayout := actualVault - commonsPayout

	return ReclaimResult{
		RemainingBacking:    remainingBacking,
		ExpiredCommonsShare: expiredCommons,
		CommonsPayout:       commonsPayout,
		IssuerPayout:        issuerPayout,
		ExcessDonation:      excess,
	}, nil
}
