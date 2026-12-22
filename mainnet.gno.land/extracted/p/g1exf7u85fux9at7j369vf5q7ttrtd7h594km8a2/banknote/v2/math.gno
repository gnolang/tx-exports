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
	RemainingBacking int64
	CommonsPayout    int64
	IssuerPayout     int64
	ExcessDonation   int64
}

// mulDivInt64 computes floor((a * b) / d) using 128-bit intermediate arithmetic
// via math/bits so intermediate products never overflow int64.
// Caller ensures a >= 0, b >= 0, d > 0 and quotient fits in int64.
func mulDivInt64(a, b, d int64) int64 {
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	quo, _ := bits.Div64(hi, lo, uint64(d))
	return int64(quo)
}

// ceilMulDivInt64 computes ceil((a * b) / d) with the same 128-bit
// intermediate as mulDivInt64.
func ceilMulDivInt64(a, b, d int64) int64 {
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	quo, rem := bits.Div64(hi, lo, uint64(d))
	if rem > 0 {
		quo++
	}
	return int64(quo)
}

// RateBps returns what one note is worth at height, in basis points of
// BackingPerUnit, and whether the series is closed for redemption.
//
// Expiring and co-funded notes are worth 100% until ExpiryHeight and nothing
// after it (closed: the unspent backing goes back to the issuer).
//
// Demurrage notes lose value linearly from 100% at StartHeight to FloorBps at
// ExpiryHeight, then stay at FloorBps forever. A demurrage series never closes,
// so the floor is always redeemable.
func RateBps(spec Spec, height int64) (rate int64, closed bool) {
	switch spec.Mode {
	case ModeDemurrage:
		if height <= spec.StartHeight {
			return BpsScale, false
		}
		if height >= spec.ExpiryHeight {
			return spec.FloorBps, false
		}
		elapsed := height - spec.StartHeight
		duration := spec.ExpiryHeight - spec.StartHeight
		decayed := mulDivInt64(BpsScale-spec.FloorBps, elapsed, duration)
		rate = BpsScale - decayed
		if rate < spec.FloorBps {
			rate = spec.FloorBps
		}
		return rate, false
	default:
		if spec.IsExpired(height) {
			return 0, true
		}
		return BpsScale, false
	}
}

// IsClosed reports whether notes of spec can no longer be redeemed at height.
func (s Spec) IsClosed(height int64) bool {
	_, closed := RateBps(s, height)
	return closed
}

// Quote computes what redeeming units of spec at height pays the holder.
//
// GrossBacking is the face value (units * BackingPerUnit). HolderPayout is the
// face value at the current rate, rounded down. CommonsShare is the part of the
// face value that has already decayed away (GrossBacking - HolderPayout); it
// is informational: the realm moves decay to the commons as it accrues, not at
// redemption time (see RequiredBacking).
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
	rate, closed := RateBps(spec, height)
	if closed {
		return QuoteResult{GrossBacking: gross, Expired: true}, nil
	}
	holder := mulDivInt64(gross, rate, BpsScale)
	return QuoteResult{
		GrossBacking: gross,
		HolderPayout: holder,
		CommonsShare: gross - holder,
		Expired:      false,
		RateBps:      rate,
	}, nil
}

// MintCost returns the ugnot price of minting units at height: the current
// value of the notes, rounded up. A note minted late in a demurrage window
// costs less than one minted at the start, so nobody pays for decay that
// happened before they held the note.
func MintCost(spec Spec, units int64, height int64) (int64, error) {
	if err := spec.Validate(); err != nil {
		return 0, err
	}
	if units <= 0 {
		return 0, errors.New("units must be positive")
	}
	if units > maxSafeInt/spec.BackingPerUnit {
		return 0, errors.New("units * backing per unit overflows int64")
	}
	if spec.IsExpired(height) {
		return 0, errors.New("series has expired")
	}
	rate, _ := RateBps(spec, height)
	return ceilMulDivInt64(units*spec.BackingPerUnit, rate, BpsScale), nil
}

// RequiredBacking returns the ugnot a series vault must hold so that every
// note in supply can be redeemed at height: supply * BackingPerUnit at the
// current rate, rounded up. Because individual payouts round down and this
// total rounds up, the vault always covers any order of redemptions.
//
// For demurrage series, anything in the vault above RequiredBacking is decay
// that has already accrued, and it belongs to the commons. Holders carry the
// decay for exactly the blocks they hold a note, whoever they are, without
// the realm tracking accounts (it cannot: realm-issued coins move by plain
// bank sends).
func RequiredBacking(spec Spec, supply int64, height int64) (int64, error) {
	if supply < 0 {
		return 0, errors.New("supply must be non-negative")
	}
	if supply > maxSafeInt/spec.BackingPerUnit {
		return 0, errors.New("supply * backing per unit overflows int64")
	}
	if spec.Mode != ModeDemurrage {
		return supply * spec.BackingPerUnit, nil
	}
	rate, _ := RateBps(spec, height)
	return ceilMulDivInt64(supply*spec.BackingPerUnit, rate, BpsScale), nil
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
// Only expiring and co-funded series close. Demurrage series never close, so
// they are rejected here. Any direct third-party ugnot donations sent to the
// sub-realm vault above required reserves are surfaced in ExcessDonation and
// swept to the issuer so no ugnot is stranded permanently.
func ReclaimSplit(spec Spec, remainingSupply, pendingCommons, matchPool, actualVault int64) (ReclaimResult, error) {
	if err := spec.Validate(); err != nil {
		return ReclaimResult{}, err
	}
	if spec.ExpiryHeight == 0 {
		return ReclaimResult{}, errors.New("series has no expiry height")
	}
	if spec.Mode == ModeDemurrage {
		return ReclaimResult{}, errors.New("demurrage series never close; the floor stays redeemable")
	}
	if remainingSupply < 0 || pendingCommons < 0 || matchPool < 0 || actualVault < 0 {
		return ReclaimResult{}, errors.New("accounting inputs must be non-negative")
	}
	if remainingSupply > maxSafeInt/spec.BackingPerUnit {
		return ReclaimResult{}, errors.New("remaining supply * backing per unit overflows int64")
	}
	remainingBacking := remainingSupply * spec.BackingPerUnit

	required := remainingBacking + pendingCommons + matchPool
	var excess int64
	if actualVault > required {
		excess = actualVault - required
	}

	commonsPayout := pendingCommons
	if commonsPayout > actualVault {
		commonsPayout = actualVault
	}
	issuerPayout := actualVault - commonsPayout

	return ReclaimResult{
		RemainingBacking: remainingBacking,
		CommonsPayout:    commonsPayout,
		IssuerPayout:     issuerPayout,
		ExcessDonation:   excess,
	}, nil
}
