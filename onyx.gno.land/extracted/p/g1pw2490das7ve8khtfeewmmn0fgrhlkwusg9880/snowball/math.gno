// Package snowball is the pure accounting behind the Snowball vault: share math that
// cannot overflow and always rounds in the vault's favour, the whole-GNS staking unit,
// the keeper bounty split and a FIFO withdrawal queue. It holds no state of its own.
package snowball

import "math/bits"

// Unit is one GNS in base units. GnoSwap stakes only whole multiples of it.
const Unit int64 = 1_000_000

// MaxBountyBps caps the keeper bounty at 1% of a harvest.
const MaxBountyBps int64 = 100

// MulDiv returns floor(a*b/c) using a 128-bit intermediate, so a*b may exceed int64.
// It panics on negative inputs, a non-positive divisor or a result above int64.
func MulDiv(a, b, c int64) int64 {
	if a < 0 || b < 0 || c <= 0 {
		panic("snowball: MulDiv needs a, b >= 0 and c > 0")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(c) {
		panic("snowball: MulDiv overflow")
	}
	q, _ := bits.Div64(hi, lo, uint64(c))
	if q > uint64(1<<63-1) {
		panic("snowball: MulDiv overflow")
	}
	return int64(q)
}

// SharesFor is how many shares a deposit of assets mints, rounded down. The +1 on both
// sides is a virtual share and asset, which makes a donation-based inflation attack
// cost the attacker more than it can take from a depositor.
func SharesFor(assets, totalShares, totalAssets int64) int64 {
	return MulDiv(assets, totalShares+1, totalAssets+1)
}

// AssetsFor is what shares are worth, rounded down.
func AssetsFor(shares, totalShares, totalAssets int64) int64 {
	return MulDiv(shares, totalAssets+1, totalShares+1)
}

// Stakeable is the largest whole-GNS amount in idle.
func Stakeable(idle int64) int64 {
	if idle <= 0 {
		return 0
	}
	return idle - idle%Unit
}

// RoundUpUnit rounds x up to a whole number of GNS.
func RoundUpUnit(x int64) int64 {
	if x <= 0 {
		return 0
	}
	if r := x % Unit; r != 0 {
		return x + Unit - r
	}
	return x
}

// SplitBounty splits a harvested reward into the keeper's bounty (bps of it, rounded
// down) and the rest, which is compounded.
func SplitBounty(reward, bps int64) (bounty, rest int64) {
	if bps < 0 || bps > MaxBountyBps {
		panic("snowball: bounty out of range")
	}
	if reward <= 0 {
		return 0, 0
	}
	bounty = MulDiv(reward, bps, 10_000)
	return bounty, reward - bounty
}
