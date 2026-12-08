// Package tickprice turns concentrated-liquidity ticks into Deloan prices.
//
// A GnoSwap (Uniswap V3) tick t means a price of 1.0001^t units of token1 per
// unit of token0. SqrtRatioAtTick reproduces Uniswap V3's TickMath exactly,
// with the same constants GnoSwap uses on mainnet (p/gnoswap/gnsmath/v1).
// Price converts that to the market engine's scale: loan units per collateral
// unit, times 1e36.
//
// SqrtRatioAtTick ports Uniswap V3's TickMath library, which Uniswap publishes
// under GPL-2.0-or-later. Deloan is GPL-3.0-or-later.
package tickprice

import (
	u256 "gno.land/p/onbloc/uint256/v0"

	"gno.land/p/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/wmath"
)

// MaxTick is the largest tick a pool can reach.
const MaxTick int32 = 887272

// PriceScale matches market.PriceScale (1e36).
var PriceScale = u256.MustFromDecimal("1000000000000000000000000000000000000")

func ratioConstants() []*u256.Uint {
	return []*u256.Uint{
		u256.MustFromHex("0xfff97272373d413259a46990580e213a"),
		u256.MustFromHex("0xfff2e50f5f656932ef12357cf3c7fdcc"),
		u256.MustFromHex("0xffe5caca7e10e4e61c3624eaa0941cd0"),
		u256.MustFromHex("0xffcb9843d60f6159c9db58835c926644"),
		u256.MustFromHex("0xff973b41fa98c081472e6896dfb254c0"),
		u256.MustFromHex("0xff2ea16466c96a3843ec78b326b52861"),
		u256.MustFromHex("0xfe5dee046a99a2a811c461f1969c3053"),
		u256.MustFromHex("0xfcbe86c7900a88aedcffc83b479aa3a4"),
		u256.MustFromHex("0xf987a7253ac413176f2b074cf7815e54"),
		u256.MustFromHex("0xf3392b0822b70005940c7a398e4b70f3"),
		u256.MustFromHex("0xe7159475a2c29b7443b29c7fa6e889d9"),
		u256.MustFromHex("0xd097f3bdfd2022b8845ad8f792aa5825"),
		u256.MustFromHex("0xa9f746462d870fdf8a65dc1f90e061e5"),
		u256.MustFromHex("0x70d869a156d2a1b890bb3df62baf32f7"),
		u256.MustFromHex("0x31be135f97d08fd981231505542fcfa6"),
		u256.MustFromHex("0x9aa508b5b7a84e1c677de54f3e99bc9"),
		u256.MustFromHex("0x5d6af8dedb81196699c329225ee604"),
		u256.MustFromHex("0x2216e584f5fa1ea926041bedfe98"),
		u256.MustFromHex("0x48a170391f7dc42444e8fa2"),
	}
}

// SqrtRatioAtTick returns sqrt(1.0001^tick) * 2^96, rounded up, exactly as
// Uniswap V3's getSqrtRatioAtTick does.
func SqrtRatioAtTick(tick int32) *u256.Uint {
	if tick > MaxTick || tick < -MaxTick {
		panic(ErrTickRange)
	}
	abs := tick
	if abs < 0 {
		abs = -abs
	}
	var ratio *u256.Uint
	if abs&1 != 0 {
		ratio = u256.MustFromHex("0xfffcb933bd6fad37aa2d162d1a594001")
	} else {
		ratio = new(u256.Uint).Lsh(u256.One(), 128)
	}
	masks := ratioConstants()
	for i := 1; i < 20; i++ {
		if abs&(1<<uint(i)) != 0 {
			p, overflow := new(u256.Uint).MulOverflow(ratio, masks[i-1])
			if overflow {
				panic(ErrTickRange)
			}
			ratio = new(u256.Uint).Rsh(p, 128)
		}
	}
	if tick > 0 {
		ratio = new(u256.Uint).Div(new(u256.Uint).SetAllOne(), ratio)
	}
	out := new(u256.Uint).Rsh(ratio, 32)
	if !new(u256.Uint).Mod(ratio, u256.NewUint(1<<32)).IsZero() {
		out = wmath.Add(out, u256.One())
	}
	return out
}

// Price returns 1.0001^tick scaled by 1e36: the value of one base unit of
// token0 in base units of token1. For the opposite direction use Price(-tick).
//
// It works through the square root in WAD, (sqrt * 1e18 / 2^96)^2, which keeps
// every intermediate inside 256 bits across the whole tick range. At the very
// bottom of the range the result rounds to zero, and callers must treat a
// zero price as invalid.
func Price(tick int32) *u256.Uint {
	sqrtX96 := SqrtRatioAtTick(tick)
	q96 := new(u256.Uint).Lsh(u256.One(), 96)
	s := wmath.MulDivDown(sqrtX96, wmath.Wad(), q96)
	p, overflow := new(u256.Uint).MulOverflow(s, s)
	if overflow {
		panic(ErrTickRange)
	}
	return p
}

// MeanTick is the time-weighted average tick between two tick cumulatives
// taken `seconds` apart, rounded toward negative infinity as Uniswap's
// OracleLibrary.consult does.
func MeanTick(older, newer int64, seconds uint32) int32 {
	if seconds == 0 {
		panic(ErrZeroWindow)
	}
	delta := newer - older
	t := delta / int64(seconds)
	if delta < 0 && delta%int64(seconds) != 0 {
		t--
	}
	if t > int64(MaxTick) || t < -int64(MaxTick) {
		panic(ErrTickRange)
	}
	return int32(t)
}
