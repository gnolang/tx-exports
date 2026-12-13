package btcspv

import (
	"errors"

	u256 "gno.land/p/onbloc/uint256/v0"
)

// ErrTimewarp rejects a period's first block dated too far before its
// parent (BIP94 time-warp protection).
var ErrTimewarp = errors.New("btcspv: first block of a period is dated too early (BIP94)")

// maxTimewarp is how far a period's first block may be dated before its parent (BIP94).
const maxTimewarp = 600

// Params holds the consensus constants a relay needs for one Bitcoin network.
type Params struct {
	Name           string
	PowLimit       *u256.Uint
	PowLimitBits   uint32
	TargetTimespan uint32 // seconds per difficulty period (two weeks)
	TargetSpacing  uint32 // seconds per block
	Interval       uint64 // blocks per difficulty period
	Bech32HRP      string // human-readable part of native segwit addresses

	// AllowMinDifficulty enables the test-network rule: a block dated more
	// than twice the target spacing after its parent may use PowLimitBits.
	AllowMinDifficulty bool
	// BIP94 (testnet4): retarget from the first block of the period and
	// reject a period's first block dated more than 600 s before its parent.
	BIP94 bool
}

// Mainnet returns the Bitcoin mainnet parameters.
func Mainnet() Params {
	return Params{
		Name:           "bitcoin-mainnet",
		PowLimit:       u256.MustFromHex("0xffffffffffffffffffffffffffffffffffffffffffffffffffffffff"), // 2^224 - 1
		PowLimitBits:   0x1d00ffff,
		TargetTimespan: 14 * 24 * 60 * 60,
		TargetSpacing:  10 * 60,
		Interval:       2016,
		Bech32HRP:      "bc",
	}
}

// Testnet4 returns the Bitcoin testnet4 parameters (BIP94).
func Testnet4() Params {
	p := Mainnet()
	p.Name = "bitcoin-testnet4"
	p.Bech32HRP = "tb"
	p.AllowMinDifficulty = true
	p.BIP94 = true
	return p
}

// RequiredBits returns the nBits a header at height must carry
// (GetNextWorkRequired in Bitcoin Core), and the period state to store with it.
//
// periodBits and periodStart describe the parent's difficulty period: the
// nBits and timestamp of its first block. Within a period every block that
// is not a min-difficulty block carries periodBits, so this is all the
// history the rules need.
func RequiredBits(p Params, height uint64, parentTime, parentBits, periodBits, periodStart, headerTime uint32) (want, newPeriodBits, newPeriodStart uint32, err error) {
	if height%p.Interval == 0 {
		if p.BIP94 && int64(headerTime) < int64(parentTime)-maxTimewarp {
			return 0, 0, 0, ErrTimewarp
		}
		base := parentBits // Bitcoin Core: the last block's nBits
		if p.BIP94 {
			base = periodBits // BIP94: the first block's nBits
		}
		next, err := NextBits(base, periodStart, parentTime, p)
		if err != nil {
			return 0, 0, 0, err
		}
		return next, next, headerTime, nil
	}
	if p.AllowMinDifficulty && int64(headerTime) > int64(parentTime)+2*int64(p.TargetSpacing) {
		return p.PowLimitBits, periodBits, periodStart, nil
	}
	return periodBits, periodBits, periodStart, nil
}

// CompactToTarget expands Bitcoin's "nBits" compact encoding into a 256-bit
// target. Negative and overflowing encodings are rejected, matching
// Bitcoin Core's arith_uint256::SetCompact checks.
func CompactToTarget(bits uint32) (*u256.Uint, error) {
	size := uint(bits >> 24)
	word := uint64(bits & 0x007fffff)
	if word != 0 && bits&0x00800000 != 0 {
		return nil, ErrBadBits
	}
	if word != 0 && (size > 34 || (word > 0xff && size > 33) || (word > 0xffff && size > 32)) {
		return nil, ErrBadBits
	}
	t := u256.NewUint(0)
	if size <= 3 {
		t.SetUint64(word >> (8 * (3 - size)))
	} else {
		t.Lsh(u256.NewUint(word), 8*(size-3))
	}
	return t, nil
}

// TargetToCompact is the inverse of CompactToTarget (arith_uint256::GetCompact).
func TargetToCompact(t *u256.Uint) uint32 {
	size := uint((t.BitLen() + 7) / 8)
	var compact uint64
	if size <= 3 {
		compact = t.Uint64() << (8 * (3 - size))
	} else {
		compact = new(u256.Uint).Rsh(t, 8*(size-3)).Uint64()
	}
	if compact&0x00800000 != 0 {
		compact >>= 8
		size++
	}
	return uint32(compact) | uint32(size)<<24
}

// WorkForTarget is the expected number of hashes to find a block at this
// target: 2^256 / (target+1), computed as Bitcoin Core does.
func WorkForTarget(t *u256.Uint) *u256.Uint {
	notT := new(u256.Uint).Not(t)
	denom := new(u256.Uint).Add(t, u256.One())
	w := new(u256.Uint).Div(notT, denom)
	return w.Add(w, u256.One())
}

// WorkForBits is WorkForTarget for a compact target.
func WorkForBits(bits uint32) (*u256.Uint, error) {
	t, err := CompactToTarget(bits)
	if err != nil {
		return nil, err
	}
	return WorkForTarget(t), nil
}

// NextBits computes the target for the first block of a new difficulty
// period (CalculateNextWorkRequired in Bitcoin Core). lastBits is the
// previous block's nBits; firstTime and lastTime are the timestamps of the
// first and last blocks of the period that just ended.
func NextBits(lastBits uint32, firstTime, lastTime uint32, p Params) (uint32, error) {
	span := int64(lastTime) - int64(firstTime)
	min := int64(p.TargetTimespan / 4)
	max := int64(p.TargetTimespan) * 4
	if span < min {
		span = min
	}
	if span > max {
		span = max
	}
	t, err := CompactToTarget(lastBits)
	if err != nil {
		return 0, err
	}
	t.Mul(t, u256.NewUint(uint64(span)))
	t.Div(t, u256.NewUint(uint64(p.TargetTimespan)))
	if t.Gt(p.PowLimit) {
		t = p.PowLimit.Clone()
	}
	return TargetToCompact(t), nil
}
