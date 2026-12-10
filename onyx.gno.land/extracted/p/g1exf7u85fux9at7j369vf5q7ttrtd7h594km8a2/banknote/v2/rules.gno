// Package banknote implements stateless integer valuation, expiry/demurrage
// accounting, and deterministic SVG banknote engraving for native realm-issued
// backed currencies.
package banknote

import (
	"errors"
	"math"
)

// Mode selects the monetary rule enforced on a banknote series.
type Mode uint8

const (
	// ModeExpiring backs each unit 1:1 with ugnot until ExpiryHeight; unredeemed
	// backing can be reclaimed by the issuer after expiry.
	ModeExpiring Mode = 1

	// ModeDemurrage applies Silvio Gesell-style linear holding decay from 100%
	// down to FloorBps over [StartHeight, ExpiryHeight). The decayed fraction
	// flows to the series Commons Vault with zero rounding dust.
	ModeDemurrage Mode = 2

	// ModeCoFunded pairs user deposits with a sponsor matching pool at MatchBps
	// to mint 100% backed notes that can only be redeemed through allowlisted
	// merchant realms (preventing self-arbitrage).
	ModeCoFunded Mode = 3
)

// BpsScale is 100.00% expressed in basis points.
const BpsScale int64 = 10000

const (
	maxTitleLen = 64
	maxSafeInt  = math.MaxInt64 / 2
)

// String returns a concise identifier for the monetary mode.
func (m Mode) String() string {
	switch m {
	case ModeExpiring:
		return "expiring"
	case ModeDemurrage:
		return "demurrage"
	case ModeCoFunded:
		return "cofunded"
	default:
		return "unknown"
	}
}

// Label returns a human-readable title for UI rendering.
func (m Mode) Label() string {
	switch m {
	case ModeExpiring:
		return "Expiring Grant"
	case ModeDemurrage:
		return "Gesell Demurrage"
	case ModeCoFunded:
		return "Co-Funded Merchant"
	default:
		return "Unknown"
	}
}

// Spec defines the immutable monetary parameters of a banknote series.
type Spec struct {
	Symbol         string
	Title          string
	Mode           Mode
	BackingPerUnit int64
	StartHeight    int64
	ExpiryHeight   int64
	FloorBps       int64
	MatchBps       int64
	MerchantOnly   bool
	MaxSupply      int64
}

// IsValidSymbol enforces the Gno v1.8.1 chain/banker base denom grammar:
// 3-16 ASCII characters, starting with [a-z], followed by [a-z0-9].
func IsValidSymbol(sym string) bool {
	n := len(sym)
	if n < 3 || n > 16 {
		return false
	}
	for i := 0; i < n; i++ {
		c := sym[i]
		if c >= 'a' && c <= 'z' {
			continue
		}
		if i > 0 && c >= '0' && c <= '9' {
			continue
		}
		return false
	}
	return true
}

// Validate checks every static invariant on Spec so downstream math cannot
// divide by zero, overflow int64, or violate mode rules.
func (s Spec) Validate() error {
	if !IsValidSymbol(s.Symbol) {
		return errors.New("symbol must be 3-16 lowercase alphanumeric chars starting with a letter")
	}
	if len(s.Title) == 0 || len(s.Title) > maxTitleLen {
		return errors.New("title length must be between 1 and 64 bytes")
	}
	for i := 0; i < len(s.Title); i++ {
		if s.Title[i] < 0x20 || s.Title[i] == 0x7f {
			return errors.New("title must not contain control characters")
		}
	}
	if s.BackingPerUnit <= 0 {
		return errors.New("backing per unit must be positive")
	}
	if s.MaxSupply <= 0 {
		return errors.New("max supply must be positive")
	}
	if s.MaxSupply > maxSafeInt/s.BackingPerUnit {
		return errors.New("max supply * backing per unit exceeds safe int64 bound")
	}
	if s.StartHeight < 0 {
		return errors.New("start height must be non-negative")
	}
	if s.ExpiryHeight < 0 {
		return errors.New("expiry height must be non-negative")
	}
	if s.ExpiryHeight > 0 && s.ExpiryHeight <= s.StartHeight {
		return errors.New("expiry height must exceed start height")
	}

	switch s.Mode {
	case ModeExpiring:
		if s.ExpiryHeight == 0 {
			return errors.New("expiring mode requires expiry height > start height")
		}
		if s.FloorBps != 0 {
			return errors.New("floor bps must be 0 for expiring mode")
		}
		if s.MatchBps != 0 {
			return errors.New("match bps must be 0 for expiring mode")
		}
	case ModeDemurrage:
		if s.ExpiryHeight == 0 {
			return errors.New("demurrage mode requires expiry height > start height")
		}
		if s.FloorBps < 0 || s.FloorBps >= BpsScale {
			return errors.New("demurrage floor bps must be in [0, 9999]")
		}
		if s.MatchBps != 0 {
			return errors.New("match bps must be 0 for demurrage mode")
		}
	case ModeCoFunded:
		if s.FloorBps != 0 {
			return errors.New("floor bps must be 0 for cofunded mode")
		}
		if s.MatchBps < 1 || s.MatchBps > 9000 {
			return errors.New("cofunded match bps must be in [1, 9000]")
		}
		if !s.MerchantOnly {
			return errors.New("cofunded mode must set merchant-only to prevent self-arbitrage")
		}
		// Ensure both user and sponsor pay at least 1 ugnot per unit so
		// CoFundUnitsForPayment can invert cleanly with zero rounding dust.
		unitSponsor := mulDivInt64(s.BackingPerUnit, s.MatchBps, BpsScale)
		unitUser := s.BackingPerUnit - unitSponsor
		if unitSponsor <= 0 || unitUser <= 0 {
			return errors.New("backing per unit too small for match bps split")
		}
	default:
		return errors.New("invalid monetary mode")
	}
	return nil
}

// IsExpired reports whether height has reached or passed ExpiryHeight.
func (s Spec) IsExpired(height int64) bool {
	return s.ExpiryHeight > 0 && height >= s.ExpiryHeight
}
