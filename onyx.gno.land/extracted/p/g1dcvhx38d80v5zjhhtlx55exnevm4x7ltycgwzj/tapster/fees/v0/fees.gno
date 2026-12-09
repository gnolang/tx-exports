// Package fees holds Tapster's bonding-trade fee rules (D9, D12).
//
//   - Platform fee: fixed 1% (100 bps) of every bonding buy/sell. It goes to the
//     per-token "fee pot" that pays for graduation first (D27).
//   - Creator tax: 0–5% (0–500 bps), chosen by the creator, paid to the creator.
//   - Total cap: 6%.
//   - Anti-snipe: during the anti-snipe window a non-creator buy pays 99% in
//     total. The excess is locked forever in the realm (never paid to the
//     creator).
//
// These fees exist ONLY inside the curve's Buy/Sell. Token transfers never pay
// any fee: Tapster tokens are plain GRC20 so GnoSwap can trade them.
package fees

import "errors"

const (
	BPS             = 10_000
	PlatformBps     = 100  // 1%, constant (no admin can change it)
	MaxCreatorBps   = 500  // 5%
	MaxTotalBps     = 600  // 6%
	AntiSnipeBps    = 9900 // 99% total during the anti-snipe window
	DefaultSnipeBlk = 2    // ≈7.6 s at Onyx's ~3.8 s blocks (spec 8.1)
)

var ErrCreatorBps = errors.New("fees: creator tax must be between 0 and 500 bps (0–5%)")

// ValidateCreatorBps checks the creator tax range.
func ValidateCreatorBps(bps int) error {
	if bps < 0 || bps > MaxCreatorBps {
		return ErrCreatorBps
	}
	return nil
}

// Split is how one gross amount is divided.
type Split struct {
	Gross    int64
	Platform int64 // to the fee pot
	Creator  int64 // to the creator
	Snipe    int64 // anti-snipe excess, locked forever
	Net      int64 // Gross - Platform - Creator - Snipe
}

func mulBps(amount int64, bps int) int64 {
	// amount*bps fits int64 for amount < 9.2e14 GNOT units; guard anyway.
	if amount > 922_337_203_685_477 {
		return amount / BPS * int64(bps)
	}
	return amount * int64(bps) / BPS
}

// Take splits a gross amount. snipe=true applies the 99% anti-snipe total.
// Platform and creator shares are rounded down; Net gets the remainder, which
// is what touches the curve.
func Take(gross int64, creatorBps int, snipe bool) Split {
	if gross < 0 {
		panic("fees: negative amount")
	}
	if err := ValidateCreatorBps(creatorBps); err != nil {
		panic(err)
	}
	s := Split{Gross: gross}
	s.Platform = mulBps(gross, PlatformBps)
	s.Creator = mulBps(gross, creatorBps)
	if snipe {
		total := mulBps(gross, AntiSnipeBps)
		s.Snipe = total - s.Platform - s.Creator
		// The creator never profits from snipers.
		s.Snipe += s.Creator
		s.Creator = 0
	}
	s.Net = gross - s.Platform - s.Creator - s.Snipe
	return s
}

// TotalBps is the effective total fee in bps.
func TotalBps(creatorBps int, snipe bool) int {
	if snipe {
		return AntiSnipeBps
	}
	return PlatformBps + creatorBps
}

// GrossForNet returns the smallest gross whose Net (non-snipe) covers net.
func GrossForNet(net int64, creatorBps int) int64 {
	keep := int64(BPS - PlatformBps - creatorBps)
	g := (net*BPS + keep - 1) / keep
	for Take(g, creatorBps, false).Net < net {
		g++
	}
	return g
}
