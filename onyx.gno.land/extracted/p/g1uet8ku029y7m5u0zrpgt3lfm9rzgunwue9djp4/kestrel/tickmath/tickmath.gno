// Package tickmath provides overflow-safe fixed-point integer arithmetic,
// price tick alignment, fee/rebate basis-point math, and AVL tree key encoding
// for the Kestrel Central Limit Order Book (CLOB).
package tickmath

import (
	"errors"
	"math/overflow"
	"strconv"
)

const (
	// PriceScale is the 6-decimal fixed-point denominator for all order prices.
	// Example: price = 1_500_000 represents 1.500000 quote units per 1.000000 base unit.
	PriceScale int64 = 1_000_000

	// BpsDenom is the basis-point denominator (10,000 bps = 100%).
	BpsDenom int64 = 10_000

	// MaxFeeBps caps taker/maker fees at 10% (1,000 bps).
	MaxFeeBps int64 = 1_000

	// MinMakerRebateBps caps maker rebates at -5% (-500 bps).
	MinMakerRebateBps int64 = -500

	// PriceKeyWidth is the fixed zero-padded width for lexicographically sorted int64 price keys.
	PriceKeyWidth = 20
)

var (
	ErrInvalidAmount = errors.New("tickmath: amount must be positive")
	ErrInvalidPrice  = errors.New("tickmath: price must be positive")
	ErrInvalidTick   = errors.New("tickmath: tick size must be positive")
	ErrInvalidBps    = errors.New("tickmath: bps out of bounds")
	ErrOverflow      = errors.New("tickmath: integer overflow")
)

// ValidateTick reports whether price is strictly positive and an exact multiple of tickSize.
func ValidateTick(price, tickSize int64) bool {
	if price <= 0 || tickSize <= 0 {
		return false
	}
	return price%tickSize == 0
}

// AlignPriceToTick snaps a positive price to the nearest tickSize boundary.
// If roundUp is true, rounds up (ceiling); otherwise rounds down (floor).
func AlignPriceToTick(price, tickSize int64, roundUp bool) (int64, error) {
	if price <= 0 {
		return 0, ErrInvalidPrice
	}
	if tickSize <= 0 {
		return 0, ErrInvalidTick
	}
	rem := price % tickSize
	if rem == 0 {
		return price, nil
	}
	if !roundUp {
		aligned := price - rem
		if aligned <= 0 {
			return tickSize, nil
		}
		return aligned, nil
	}
	aligned, ok := overflow.Add64(price, tickSize-rem)
	if !ok {
		return 0, ErrOverflow
	}
	return aligned, nil
}

// CalcQuoteCost computes floor((price * baseQty) / PriceScale) without intermediate int64 overflow.
func CalcQuoteCost(price, baseQty int64) (int64, error) {
	if price <= 0 {
		return 0, ErrInvalidPrice
	}
	if baseQty < 0 {
		return 0, ErrInvalidAmount
	}
	if baseQty == 0 {
		return 0, nil
	}
	// Decompose baseQty = q*PriceScale + r so intermediate products stay well below MaxInt64.
	q := baseQty / PriceScale
	r := baseQty % PriceScale

	part1, ok := overflow.Mul64(price, q)
	if !ok {
		return 0, ErrOverflow
	}
	// For r < 1e6, if price <= 9e12 then price*r <= 9e18 < MaxInt64.
	// Further decompose price if needed to guarantee zero overflow across full int64 range.
	pq := price / PriceScale
	pr := price % PriceScale
	part2A, ok := overflow.Mul64(pq, r)
	if !ok {
		return 0, ErrOverflow
	}
	part2B := (pr * r) / PriceScale // pr < 1e6, r < 1e6 => pr*r < 1e12 (never overflows)

	sum1, ok := overflow.Add64(part1, part2A)
	if !ok {
		return 0, ErrOverflow
	}
	total, ok := overflow.Add64(sum1, part2B)
	if !ok {
		return 0, ErrOverflow
	}
	return total, nil
}

// CalcQuoteCostCeil computes ceil((price * baseQty) / PriceScale) without overflow.
// Used when locking buyer quote escrow so rounding never leaves the vault under-collateralized.
func CalcQuoteCostCeil(price, baseQty int64) (int64, error) {
	floorVal, err := CalcQuoteCost(price, baseQty)
	if err != nil {
		return 0, err
	}
	if baseQty == 0 {
		return 0, nil
	}
	// Remainder exists iff ((price % PriceScale) * (baseQty % PriceScale)) % PriceScale != 0.
	rem := ((price % PriceScale) * (baseQty % PriceScale)) % PriceScale
	if rem != 0 {
		res, ok := overflow.Add64(floorVal, 1)
		if !ok {
			return 0, ErrOverflow
		}
		return res, nil
	}
	return floorVal, nil
}

// CalcFeeBps computes floor((amount * bps) / 10_000) safely.
// Supports positive fees (e.g. +10 bps) and negative maker rebates (e.g. -2 bps).
func CalcFeeBps(amount, bps int64) (int64, error) {
	if amount < 0 {
		return 0, ErrInvalidAmount
	}
	if bps < MinMakerRebateBps || bps > MaxFeeBps {
		return 0, ErrInvalidBps
	}
	if amount == 0 || bps == 0 {
		return 0, nil
	}
	neg := bps < 0
	absBps := bps
	if neg {
		absBps = -bps
	}
	q := amount / BpsDenom
	r := amount % BpsDenom

	part1, ok := overflow.Mul64(q, absBps)
	if !ok {
		return 0, ErrOverflow
	}
	part2 := (r * absBps) / BpsDenom
	fee, ok := overflow.Add64(part1, part2)
	if !ok {
		return 0, ErrOverflow
	}
	if neg {
		return -fee, nil
	}
	return fee, nil
}

// CalcMidPrice returns the integer midpoint between bestBid and bestAsk without overflow.
func CalcMidPrice(bestBid, bestAsk int64) int64 {
	if bestBid <= 0 && bestAsk <= 0 {
		return 0
	}
	if bestBid <= 0 {
		return bestAsk
	}
	if bestAsk <= 0 {
		return bestBid
	}
	return bestBid + (bestAsk-bestBid)/2
}

// CalcSpreadBps returns the bid-ask spread in basis points relative to mid-price.
func CalcSpreadBps(bestBid, bestAsk int64) int64 {
	if bestBid <= 0 || bestAsk <= 0 || bestAsk <= bestBid {
		return 0
	}
	mid := CalcMidPrice(bestBid, bestAsk)
	if mid <= 0 {
		return 0
	}
	diff := bestAsk - bestBid
	// (diff * 10_000) / mid using safe decomposition
	num, ok := overflow.Mul64(diff, BpsDenom)
	if ok {
		return num / mid
	}
	return (diff / mid) * BpsDenom
}

// CalcVWAP computes volume-weighted average price = (totalQuote * PriceScale) / totalBase.
func CalcVWAP(totalQuote, totalBase int64) int64 {
	if totalQuote <= 0 || totalBase <= 0 {
		return 0
	}
	num, ok := overflow.Mul64(totalQuote, PriceScale)
	if ok {
		return num / totalBase
	}
	q := totalQuote / totalBase
	r := totalQuote % totalBase
	p1, ok := overflow.Mul64(q, PriceScale)
	if !ok {
		return 0
	}
	p2 := (r * PriceScale) / totalBase
	return p1 + p2
}

// PadPriceKey encodes a non-negative int64 into a 20-character zero-padded decimal string
// so that AVL tree lexicographical order matches strict numerical ascending order.
func PadPriceKey(price int64) string {
	if price < 0 {
		panic("tickmath: negative price key")
	}
	s := strconv.FormatInt(price, 10)
	if len(s) >= PriceKeyWidth {
		return s
	}
	const zeros = "00000000000000000000"
	return zeros[:PriceKeyWidth-len(s)] + s
}

// PadUint64Key encodes a uint64 order ID into a 20-character zero-padded decimal string.
func PadUint64Key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= PriceKeyWidth {
		return s
	}
	const zeros = "00000000000000000000"
	return zeros[:PriceKeyWidth-len(s)] + s
}

// FormatFixed formats a scaled integer (e.g. 1_250_000 with scale=1_000_000, showDecimals=4)
// as a deterministic decimal string ("1.2500") without floating-point math.
func FormatFixed(val, scale int64, showDecimals int) string {
	if scale <= 0 {
		return strconv.FormatInt(val, 10)
	}
	neg := val < 0
	if neg {
		val = -val
	}
	whole := val / scale
	frac := val % scale

	scaleStr := strconv.FormatInt(scale, 10)
	scaleDigits := len(scaleStr) - 1
	if scaleDigits <= 0 || showDecimals <= 0 {
		if neg {
			return "-" + strconv.FormatInt(whole, 10)
		}
		return strconv.FormatInt(whole, 10)
	}

	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < scaleDigits {
		fracStr = "0" + fracStr
	}
	if showDecimals < len(fracStr) {
		fracStr = fracStr[:showDecimals]
	}
	prefix := ""
	if neg {
		prefix = "-"
	}
	return prefix + strconv.FormatInt(whole, 10) + "." + fracStr
}
