// Package vbchart holds the stateless helpers behind VietBoard: fixed-point
// number formatting, percentage changes in basis points, unicode sparklines
// and small SVG line charts that gnoweb renders inline.
//
// Every value is an int64 in fixed point: a series with Decimals=2 stores
// 25990.50 as 2599050. No floats are used anywhere, so output is exact and
// deterministic.
package vbchart

import "strconv"

// pow10 returns 10^n for 0 <= n <= 18.
func pow10(n int) int64 {
	if n < 0 || n > 18 {
		panic("vbchart: decimals out of range")
	}
	p := int64(1)
	for i := 0; i < n; i++ {
		p *= 10
	}
	return p
}

// groupThousands inserts a comma every three digits of a non-negative
// integer string.
func groupThousands(digits string) string {
	n := len(digits)
	if n <= 3 {
		return digits
	}
	out := make([]byte, 0, n+n/3)
	lead := n % 3
	if lead == 0 {
		lead = 3
	}
	out = append(out, digits[:lead]...)
	for i := lead; i < n; i += 3 {
		out = append(out, ',')
		out = append(out, digits[i:i+3]...)
	}
	return string(out)
}

// FormatInt formats an integer with thousands separators: 134900000 -> "134,900,000".
func FormatInt(v int64) string {
	return FormatFixed(v, 0)
}

// FormatFixed formats a fixed-point value: FormatFixed(2599050, 2) -> "25,990.50".
func FormatFixed(v int64, decimals int) string {
	neg := v < 0
	if neg {
		v = -v
	}
	p := pow10(decimals)
	whole := groupThousands(strconv.FormatInt(v/p, 10))
	s := whole
	if decimals > 0 {
		frac := strconv.FormatInt(v%p, 10)
		for len(frac) < decimals {
			frac = "0" + frac
		}
		s += "." + frac
	}
	if neg {
		return "-" + s
	}
	return s
}

// FormatSigned is FormatFixed with an explicit "+" for positive values.
func FormatSigned(v int64, decimals int) string {
	if v > 0 {
		return "+" + FormatFixed(v, decimals)
	}
	return FormatFixed(v, decimals)
}

// Compact formats large values with a K/M/B suffix and one decimal:
// Compact(134900000, 0) -> "134.9M". Values under 10,000 are shown in full.
func Compact(v int64, decimals int) string {
	whole := v / pow10(decimals)
	neg := whole < 0
	if neg {
		whole = -whole
	}
	var unit int64
	suffix := ""
	switch {
	case whole >= 1000000000:
		unit, suffix = 1000000000, "B"
	case whole >= 1000000:
		unit, suffix = 1000000, "M"
	case whole >= 10000:
		unit, suffix = 1000, "K"
	default:
		return FormatFixed(v, decimals)
	}
	tenths := (whole*10 + unit/2) / unit
	s := strconv.FormatInt(tenths/10, 10) + "." + strconv.FormatInt(tenths%10, 10) + suffix
	if neg {
		return "-" + s
	}
	return s
}

// ChangeBps returns the change from a to b in basis points (1 bp = 0.01%),
// rounded half away from zero. It returns 0 when a is 0.
func ChangeBps(a, b int64) int64 {
	if a == 0 {
		return 0
	}
	num := (b - a) * 10000
	q := num / a
	r := num % a
	// round half away from zero
	if r != 0 {
		absR := r
		if absR < 0 {
			absR = -absR
		}
		absA := a
		if absA < 0 {
			absA = -absA
		}
		if absR*2 >= absA {
			if (num < 0) != (a < 0) {
				q--
			} else {
				q++
			}
		}
	}
	return q
}

// FormatBps formats basis points as a signed percentage: 123 -> "+1.23%".
func FormatBps(bps int64) string {
	if bps == 0 {
		return "0.00%"
	}
	return FormatSigned(bps, 2) + "%"
}

// Arrow returns a direction marker for a change.
func Arrow(delta int64) string {
	switch {
	case delta > 0:
		return "▲"
	case delta < 0:
		return "▼"
	}
	return "•"
}
