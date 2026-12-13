// Package cpmm implements a deterministic, integer-only Complete-Set Constant
// Product Market Maker (x * y = k) for binary YES/NO prediction markets on Gno.
//
// Every complete set (1 YES + 1 NO) is backed 1:1 by 1 unit of collateral
// (e.g. 1 ugnot). Intermediate products and square roots use exact 128-bit
// unsigned arithmetic via math/bits so large pools never overflow int64, and
// rounding strictly preserves newYes * newNo >= oldYes * oldNo in favor of
// pool solvency.
package cpmm

import (
	"errors"
	"math/bits"
)

const (
	// BpsDenom is 100% expressed in basis points.
	BpsDenom int64 = 10000
	// MinProbBps is the minimum allowed initial YES probability (5%).
	MinProbBps int64 = 500
	// MaxProbBps is the maximum allowed initial YES probability (95%).
	MaxProbBps int64 = 9500
	// MaxFeeBps is the maximum allowed trading fee (5%).
	MaxFeeBps int64 = 500
	// MaxReserve caps single-side reserve at 1e15 ugnot (1B GNOT) so quadratic
	// discriminants (<= 9e30) stay safely below uint128 max (3.4e38).
	MaxReserve int64 = 1_000_000_000_000_000
)

var (
	ErrInvalidSeed   = errors.New("cpmm: seed collateral must be between 1 and MaxReserve")
	ErrInvalidProb   = errors.New("cpmm: initial probability must be between 500 and 9500 bps")
	ErrInvalidFee    = errors.New("cpmm: fee must be between 0 and 500 bps")
	ErrInvalidAmount = errors.New("cpmm: trade amount out of valid range")
	ErrPoolEmpty     = errors.New("cpmm: pool reserves must be positive")
	ErrAmountTooLow  = errors.New("cpmm: net trade amount too small")
	ErrPayoutTooLow  = errors.New("cpmm: resulting payout is zero")
)

// Pool holds the YES and NO share reserves of a binary prediction market AMM.
type Pool struct {
	YesReserve int64
	NoReserve  int64
	FeeBps     int64
}

// NewPool initializes a binary CPMM pool funded by seedUgnot complete sets.
//
// When initialYesBps != 5000, the scarcer side has fewer shares placed into the
// pool than seedUgnot, and the difference is returned as creatorYesSurplus or
// creatorNoSurplus so total minted YES == total minted NO == seedUgnot with
// zero trapped collateral.
func NewPool(seedUgnot, initialYesBps, feeBps int64) (pool *Pool, creatorYesSurplus int64, creatorNoSurplus int64, err error) {
	if seedUgnot <= 0 || seedUgnot > MaxReserve {
		return nil, 0, 0, ErrInvalidSeed
	}
	if initialYesBps < MinProbBps || initialYesBps > MaxProbBps {
		return nil, 0, 0, ErrInvalidProb
	}
	if feeBps < 0 || feeBps > MaxFeeBps {
		return nil, 0, 0, ErrInvalidFee
	}

	var yesRes, noRes int64
	switch {
	case initialYesBps == BpsDenom/2:
		yesRes = seedUgnot
		noRes = seedUgnot
	case initialYesBps > BpsDenom/2:
		// YES is favored -> YES shares are scarcer than NO shares.
		// ProbYes = No / (Yes + No) = p/10000 => Yes = No * (10000 - p) / p.
		noRes = seedUgnot
		yesRes = mulDivFloor(seedUgnot, BpsDenom-initialYesBps, initialYesBps)
		if yesRes < 1 {
			yesRes = 1
		}
		creatorYesSurplus = seedUgnot - yesRes
	default:
		// NO is favored -> NO shares are scarcer than YES shares.
		// ProbYes = No / (Yes + No) = p/10000 => No = Yes * p / (10000 - p).
		yesRes = seedUgnot
		noRes = mulDivFloor(seedUgnot, initialYesBps, BpsDenom-initialYesBps)
		if noRes < 1 {
			noRes = 1
		}
		creatorNoSurplus = seedUgnot - noRes
	}

	return &Pool{
		YesReserve: yesRes,
		NoReserve:  noRes,
		FeeBps:     feeBps,
	}, creatorYesSurplus, creatorNoSurplus, nil
}

// ProbYesBps returns the implied probability of YES in basis points (0..10000).
func (p *Pool) ProbYesBps() int64 {
	if p == nil || p.YesReserve <= 0 || p.NoReserve <= 0 {
		return 0
	}
	return probYesBps(p.YesReserve, p.NoReserve)
}

// QuoteBuy simulates buying YES (buyYes=true) or NO (buyYes=false) with
// amountIn units of collateral without mutating the pool.
func (p *Pool) QuoteBuy(buyYes bool, amountIn int64) (sharesOut int64, fee int64, newYesProbBps int64, err error) {
	newYes, newNo, sharesOut, fee, err := p.calcBuy(buyYes, amountIn)
	if err != nil {
		return 0, 0, 0, err
	}
	return sharesOut, fee, probYesBps(newYes, newNo), nil
}

// ApplyBuy executes a buy trade and mutates the pool reserves in place.
// Returns the shares credited to the buyer and the fee retained by the vault.
func (p *Pool) ApplyBuy(buyYes bool, amountIn int64) (sharesOut int64, fee int64, err error) {
	newYes, newNo, sharesOut, fee, err := p.calcBuy(buyYes, amountIn)
	if err != nil {
		return 0, 0, err
	}
	p.YesReserve = newYes
	p.NoReserve = newNo
	return sharesOut, fee, nil
}

// QuoteSell simulates selling sharesIn YES or NO shares back into collateral
// without mutating the pool. Returns net payout after fee and the fee retained.
func (p *Pool) QuoteSell(sellYes bool, sharesIn int64) (payout int64, fee int64, newYesProbBps int64, err error) {
	newYes, newNo, payout, fee, err := p.calcSell(sellYes, sharesIn)
	if err != nil {
		return 0, 0, 0, err
	}
	return payout, fee, probYesBps(newYes, newNo), nil
}

// ApplySell executes a sell trade and mutates the pool reserves in place.
// Returns net collateral payout to the seller and the fee retained by the vault.
// Callers reduce market collateral by (payout + fee) and add fee to FeesAccrued.
func (p *Pool) ApplySell(sellYes bool, sharesIn int64) (payout int64, fee int64, err error) {
	newYes, newNo, payout, fee, err := p.calcSell(sellYes, sharesIn)
	if err != nil {
		return 0, 0, err
	}
	p.YesReserve = newYes
	p.NoReserve = newNo
	return payout, fee, nil
}

func (p *Pool) calcBuy(buyYes bool, amountIn int64) (newYes, newNo, sharesOut, fee int64, err error) {
	if p == nil || p.YesReserve <= 0 || p.NoReserve <= 0 {
		return 0, 0, 0, 0, ErrPoolEmpty
	}
	if amountIn <= 0 || amountIn > MaxReserve {
		return 0, 0, 0, 0, ErrInvalidAmount
	}

	fee = mulDivFloor(amountIn, p.FeeBps, BpsDenom)
	netIn := amountIn - fee
	if netIn <= 0 {
		return 0, 0, 0, 0, ErrAmountTooLow
	}

	k := u128Mul(uint64(p.YesReserve), uint64(p.NoReserve))

	if buyYes {
		if p.NoReserve > MaxReserve-netIn {
			return 0, 0, 0, 0, ErrInvalidAmount
		}
		newNo = p.NoReserve + netIn
		newYesU, ok := u128CeilDiv64(k, uint64(newNo))
		if !ok || newYesU < 1 || int64(newYesU) > p.YesReserve {
			return 0, 0, 0, 0, ErrAmountTooLow
		}
		newYes = int64(newYesU)
		swapped := p.YesReserve - newYes
		sharesOut = netIn + swapped
		return newYes, newNo, sharesOut, fee, nil
	}

	if p.YesReserve > MaxReserve-netIn {
		return 0, 0, 0, 0, ErrInvalidAmount
	}
	newYes = p.YesReserve + netIn
	newNoU, ok := u128CeilDiv64(k, uint64(newYes))
	if !ok || newNoU < 1 || int64(newNoU) > p.NoReserve {
		return 0, 0, 0, 0, ErrAmountTooLow
	}
	newNo = int64(newNoU)
	swapped := p.NoReserve - newNo
	sharesOut = netIn + swapped
	return newYes, newNo, sharesOut, fee, nil
}

func (p *Pool) calcSell(sellYes bool, sharesIn int64) (newYes, newNo, payout, fee int64, err error) {
	if p == nil || p.YesReserve <= 0 || p.NoReserve <= 0 {
		return 0, 0, 0, 0, ErrPoolEmpty
	}
	if sharesIn <= 0 || sharesIn > MaxReserve {
		return 0, 0, 0, 0, ErrInvalidAmount
	}

	var resA, resB int64
	if sellYes {
		resA = p.YesReserve
		resB = p.NoReserve
	} else {
		resA = p.NoReserve
		resB = p.YesReserve
	}

	// Solve (resA + sharesIn - g) * (resB - g) >= resA * resB for largest integer g.
	// g^2 - (resA + resB + sharesIn)*g + sharesIn*resB = 0
	// sum <= 3 * MaxReserve = 3e15 < 2^52, so sum^2 <= 9e30 < 2^128.
	sum := uint64(resA) + uint64(resB) + uint64(sharesIn)
	sumSq := u128Mul(sum, sum)
	sb := u128Mul(uint64(sharesIn), uint64(resB))
	fourSB := u128Shl2(sb)
	disc := u128Sub(sumSq, fourSB)

	rootCeil := u128CeilSqrt(disc)
	if rootCeil >= sum {
		return 0, 0, 0, 0, ErrPayoutTooLow
	}
	grossOut := int64((sum - rootCeil) / 2)

	if grossOut >= resB {
		grossOut = resB - 1
	}
	if grossOut > sharesIn {
		grossOut = sharesIn
	}
	k := u128Mul(uint64(resA), uint64(resB))
	for grossOut > 0 {
		candA := resA + sharesIn - grossOut
		candB := resB - grossOut
		if candA > 0 && candB > 0 && u128Cmp(u128Mul(uint64(candA), uint64(candB)), k) >= 0 {
			break
		}
		grossOut--
	}
	if grossOut <= 0 {
		return 0, 0, 0, 0, ErrPayoutTooLow
	}

	fee = mulDivFloor(grossOut, p.FeeBps, BpsDenom)
	payout = grossOut - fee
	if payout <= 0 {
		return 0, 0, 0, 0, ErrPayoutTooLow
	}

	outA := resA + sharesIn - grossOut
	outB := resB - grossOut
	if sellYes {
		return outA, outB, payout, fee, nil
	}
	return outB, outA, payout, fee, nil
}

func probYesBps(yesRes, noRes int64) int64 {
	total := uint64(yesRes) + uint64(noRes)
	if total == 0 {
		return 0
	}
	num := u128Mul(uint64(noRes), uint64(BpsDenom))
	q, _ := u128Div64(num, total)
	return int64(q)
}

func mulDivFloor(a, b, denom int64) int64 {
	prod := u128Mul(uint64(a), uint64(b))
	q, _ := u128Div64(prod, uint64(denom))
	return int64(q)
}

// --- Exact 128-bit unsigned integer helpers (zero heap allocations) ---

type u128 struct {
	hi uint64
	lo uint64
}

func u128Mul(a, b uint64) u128 {
	hi, lo := bits.Mul64(a, b)
	return u128{hi: hi, lo: lo}
}

func u128Shl2(a u128) u128 {
	return u128{
		hi: (a.hi << 2) | (a.lo >> 62),
		lo: a.lo << 2,
	}
}

func u128Sub(a, b u128) u128 {
	lo, borrow := bits.Sub64(a.lo, b.lo, 0)
	hi, _ := bits.Sub64(a.hi, b.hi, borrow)
	return u128{hi: hi, lo: lo}
}

func u128Cmp(a, b u128) int {
	if a.hi < b.hi {
		return -1
	}
	if a.hi > b.hi {
		return 1
	}
	if a.lo < b.lo {
		return -1
	}
	if a.lo > b.lo {
		return 1
	}
	return 0
}

// u128Div64 divides a 128-bit unsigned integer by d (>0), returning low 64-bit
// quotient (assuming quotient fits in uint64) and remainder.
func u128Div64(a u128, d uint64) (uint64, uint64) {
	remHi := a.hi % d
	return bits.Div64(remHi, a.lo, d)
}

// u128CeilDiv64 returns ceil(a / d) and whether the result fits in int64.
func u128CeilDiv64(a u128, d uint64) (uint64, bool) {
	if d == 0 || a.hi >= d {
		return 0, false
	}
	q, rem := bits.Div64(a.hi, a.lo, d)
	if rem > 0 {
		q++
	}
	return q, q <= uint64(MaxReserve)
}

// u128CeilSqrt returns the smallest uint64 r such that r*r >= a.
func u128CeilSqrt(a u128) uint64 {
	if a.hi == 0 && a.lo == 0 {
		return 0
	}
	// Binary search on [1, 2^64-1]; converges in at most 64 iterations.
	var lo uint64 = 1
	var hi uint64 = ^uint64(0)
	// Tighten upper bound using bit length.
	var bitLen int
	if a.hi > 0 {
		bitLen = 64 + bits.Len64(a.hi)
	} else {
		bitLen = bits.Len64(a.lo)
	}
	shift := uint((bitLen + 1) / 2)
	if shift < 64 {
		hi = uint64(1) << shift
	}
	for lo < hi {
		mid := lo + (hi-lo)/2
		sq := u128Mul(mid, mid)
		if u128Cmp(sq, a) < 0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}
