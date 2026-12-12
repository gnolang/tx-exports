package gnoswap_twap

import (
	"errors"
	"math/bits"
)

const (
	// MinTick and MaxTick match Uniswap V3 / GnoSwap CLMM global tick bounds.
	MinTick int32 = -887272
	MaxTick int32 = 887272
)

var (
	ErrTickOutOfRange = errors.New("gnoswap_twap: tick out of CLMM bounds")
	ErrPriceOverflow  = errors.New("gnoswap_twap: converted price overflows uint64")
)

// fp represents a normalized unsigned binary floating-point value: mant * 2^(exp - 63),
// where mant >= 1<<63 for all non-zero values (~19 decimal digits of precision, zero float64).
type fp struct {
	mant uint64
	exp  int
}

func fpFromUint64(v uint64) fp {
	if v == 0 {
		return fp{}
	}
	lz := bits.LeadingZeros64(v)
	return fp{
		mant: v << uint(lz),
		exp:  63 - lz,
	}
}

func fpMul(a, b fp) fp {
	if a.mant == 0 || b.mant == 0 {
		return fp{}
	}
	hi, lo := bits.Mul64(a.mant, b.mant)
	lz := bits.LeadingZeros64(hi)
	var mant uint64
	if lz == 0 {
		mant = hi
		if lo >= (uint64(1) << 63) {
			if mant == ^uint64(0) {
				mant >>= 1
				return fp{mant: mant, exp: a.exp + b.exp + 2}
			}
			mant++
		}
		return fp{mant: mant, exp: a.exp + b.exp + 1}
	}
	mant = (hi << uint(lz)) | (lo >> uint(64-lz))
	return fp{
		mant: mant,
		exp:  a.exp + b.exp + 1 - lz,
	}
}

func fpDiv(a, b fp) fp {
	if b.mant == 0 {
		panic("gnoswap_twap: division by zero")
	}
	if a.mant == 0 {
		return fp{}
	}
	var q uint64
	var exp int
	if a.mant >= b.mant {
		q, _ = bits.Div64(a.mant>>1, a.mant<<63, b.mant)
		exp = a.exp - b.exp
	} else {
		q, _ = bits.Div64(a.mant, 0, b.mant)
		exp = a.exp - b.exp - 1
	}
	lz := bits.LeadingZeros64(q)
	return fp{
		mant: q << uint(lz),
		exp:  exp - lz,
	}
}

func fpPow(base fp, n uint32) fp {
	res := fpFromUint64(1)
	cur := base
	for n > 0 {
		if n&1 == 1 {
			res = fpMul(res, cur)
		}
		n >>= 1
		if n > 0 {
			cur = fpMul(cur, cur)
		}
	}
	return res
}

func fpToUint64(x fp) (uint64, bool) {
	if x.mant == 0 || x.exp < 0 {
		return 0, true
	}
	if x.exp >= 64 {
		return 0, false
	}
	shift := uint(63 - x.exp)
	val := x.mant >> shift
	// Nearest-half rounding to avoid systematic floor bias
	if shift > 0 && ((x.mant >> (shift - 1)) & 1) == 1 {
		if val == ^uint64(0) {
			return 0, false
		}
		val++
	}
	return val, true
}

// TickToPrice converts a GnoSwap CLMM arithmetic mean tick into an unsigned fixed-point price
// scaled by 10^outDecimals, representing token1 per token0 (or token0 per token1 when invert=true).
func TickToPrice(tick int32, token0Decimals, token1Decimals, outDecimals uint8, invert bool) (uint64, error) {
	if tick < MinTick || tick > MaxTick {
		return 0, ErrTickOutOfRange
	}
	effTick := tick
	d0, d1 := token0Decimals, token1Decimals
	if invert {
		effTick = -effTick
		d0, d1 = d1, d0
	}

	var priceFP fp
	if effTick >= 0 {
		step := fpDiv(fpFromUint64(10001), fpFromUint64(10000))
		priceFP = fpPow(step, uint32(effTick))
	} else {
		invStep := fpDiv(fpFromUint64(10000), fpFromUint64(10001))
		priceFP = fpPow(invStep, uint32(-effTick))
	}

	// Multiply by 10^(d0 - d1 + outDecimals)
	tenShift := int(d0) - int(d1) + int(outDecimals)
	if tenShift >= 0 {
		scale := fpPow(fpFromUint64(10), uint32(tenShift))
		priceFP = fpMul(priceFP, scale)
	} else {
		scale := fpPow(fpFromUint64(10), uint32(-tenShift))
		priceFP = fpDiv(priceFP, scale)
	}

	out, ok := fpToUint64(priceFP)
	if !ok || out == 0 {
		return 0, ErrPriceOverflow
	}
	return out, nil
}

// CmpUintDec compares two unsigned decimal integer strings (e.g., GnoSwap uint128 liquidity strings).
// Returns -1 if a < b, 0 if a == b, +1 if a > b, and false if either is invalid.
func CmpUintDec(a, b string) (int, bool) {
	na, ok := normalizeUintDec(a)
	if !ok {
		return 0, false
	}
	nb, ok := normalizeUintDec(b)
	if !ok {
		return 0, false
	}
	if len(na) < len(nb) {
		return -1, true
	}
	if len(na) > len(nb) {
		return 1, true
	}
	if na < nb {
		return -1, true
	}
	if na > nb {
		return 1, true
	}
	return 0, true
}

func normalizeUintDec(s string) (string, bool) {
	if len(s) == 0 {
		return "", false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return "", false
		}
	}
	i := 0
	for i < len(s)-1 && s[i] == '0' {
		i++
	}
	return s[i:], true
}
