package rangekeeper

import (
	"strconv"
	"strings"

	rm "gno.land/p/g1fc9e5fhnpzx2y57qnyas78cnd4wk9n5lcu6ajf/rangemath"
	"gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/r/nt/grc20reg/v0"
)

const wugnotKey = "gno.land/r/gnoland/wugnot.wugnot"

// tokenInfo returns a token's symbol and decimals for display. Wrapped GNOT
// counts in ugnot, so it is shown as GNOT with 6 decimals, as GnoSwap does.
func tokenInfo(tokenKey string) (string, int) {
	if tokenKey == wugnotKey {
		return "GNOT", 6
	}
	t := grc20reg.Get(tokenKey)
	if t == nil {
		return tokenKey, 0
	}
	return t.GetSymbol(), t.GetDecimals()
}

func symbol(tokenKey string) string {
	s, _ := tokenInfo(tokenKey)
	return s
}

// fmtAmount prints a token amount with its symbol, at most 4 decimals. A
// positive amount too small to show reads "under 0.0001", never "0".
func fmtAmount(tokenKey string, amount int64) string {
	sym, dec := tokenInfo(tokenKey)
	s := trimDecimals(rm.FormatFixed(u256.NewUintFromInt64(amount), dec), 4)
	if amount > 0 && strings.Trim(s, "0.") == "" {
		s = "under 0.0001"
	}
	return s + " " + sym
}

// fmtPrice prints the price of token0 in token1 at a tick: "4.0573".
func fmtPrice(g *Guard, tick int32) string {
	_, d0 := tokenInfo(g.Token0)
	_, d1 := tokenInfo(g.Token1)
	return trimDecimals(rm.PriceAtTick(tick, 8, d0-d1), 4)
}

// priceUnit names the price fmtPrice prints: "GNS per GNOT".
func priceUnit(g *Guard) string {
	return symbol(g.Token1) + " per " + symbol(g.Token0)
}

// fmtRange prints a range as prices: "3.8200 to 4.3010 GNS per GNOT".
func fmtRange(g *Guard, lower, upper int32) string {
	return fmtPrice(g, lower) + " to " + fmtPrice(g, upper)
}

// widthWords prints how wide a new range really is, as a percentage of the
// price: "10.7%". A range is 2×spread ticks rounded to whole tick spacings,
// at least one, the same rounding rangemath.Centered applies.
func widthWords(spreadBps uint64, spacing int32) string {
	if spacing <= 0 {
		return "?"
	}
	steps := (2*int64(spreadBps) + int64(spacing)/2) / int64(spacing)
	if steps < 1 {
		steps = 1
	}
	if steps*int64(spacing) > int64(rm.MaxTick) {
		return "?"
	}
	return pctFromTicks(int32(steps) * spacing) + "%"
}

// pctFromTicks prints |1.0001^ticks - 1| as a percentage with one decimal.
func pctFromTicks(ticks int32) string {
	if ticks < rm.MinTick || ticks > rm.MaxTick {
		return "?"
	}
	sq := gnsmath.TickMathGetSqrtRatioAtTick(ticks)
	scale := u256.NewUint(1000) // per mille, so one decimal of a percent
	p := u256.MulDiv(rm.PriceX96(sq), scale, q96())
	v := p.Uint64()
	var d uint64
	if v >= 1000 {
		d = v - 1000
	} else {
		d = 1000 - v
	}
	return strconv.FormatUint(d/10, 10) + "." + strconv.FormatUint(d%10, 10)
}

func trimDecimals(s string, keep int) string {
	dot := strings.Index(s, ".")
	if dot < 0 || len(s)-dot-1 <= keep {
		return s
	}
	s = s[:dot+1+keep]
	s = strings.TrimRight(s, "0")
	return strings.TrimSuffix(s, ".")
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:7] + "..." + s[len(s)-4:]
}

func q96() *u256.Uint {
	return u256.Zero().Lsh(u256.One(), 96)
}
