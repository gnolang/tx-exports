package kimchi

import "strconv"

// FormatFixed prints a fixed-point value with thousands separators and the
// given number of decimals, rounding half away from zero. scale must be a
// power of ten (KRWScale, USDScale, FXScale) and decimals no more than its
// number of digits. Example: FormatFixed(14123456, FXScale, 2) is "1,412.35".
func FormatFixed(v, scale int64, decimals int) string {
	if scale <= 0 {
		return "?"
	}
	pow := int64(1)
	for i := 0; i < decimals; i++ {
		pow *= 10
	}
	if pow > scale {
		pow = scale
	}
	neg := v < 0
	u := uint64(v)
	if neg {
		u = uint64(-(v + 1)) + 1 // safe for the minimum int64
	}
	whole := u / uint64(scale)
	frac := u % uint64(scale)
	div := uint64(scale / pow)
	frac = (frac + div/2) / div
	if frac >= uint64(pow) {
		whole++
		frac -= uint64(pow)
	}
	out := groupThousands(strconv.FormatUint(whole, 10))
	if decimals > 0 {
		f := strconv.FormatUint(frac, 10)
		for len(f) < decimals {
			f = "0" + f
		}
		out += "." + f
	}
	if neg && (whole != 0 || frac != 0) {
		out = "-" + out
	}
	return out
}

// FormatPPM prints a premium in ppm as a signed percent with two decimals:
// 12_345 is "+1.23%", -5_000 is "-0.50%", 0 is "0.00%".
func FormatPPM(ppm int64) string {
	s := FormatFixed(ppm, 10_000, 2)
	if ppm > 0 && s != "0.00" {
		s = "+" + s
	}
	return s + "%"
}

func groupThousands(s string) string {
	if len(s) <= 3 {
		return s
	}
	head := len(s) % 3
	out := ""
	if head > 0 {
		out = s[:head]
	}
	for i := head; i < len(s); i += 3 {
		if out != "" {
			out += ","
		}
		out += s[i : i+3]
	}
	return out
}

var sparkRunes = []string{"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}

// Sparkline draws vals as a row of eight-level block characters scaled
// between their own minimum and maximum. A flat series draws at the middle.
func Sparkline(vals []int64) string {
	if len(vals) == 0 {
		return ""
	}
	lo, hi := vals[0], vals[0]
	for _, v := range vals {
		if v < lo {
			lo = v
		}
		if v > hi {
			hi = v
		}
	}
	out := ""
	for _, v := range vals {
		idx := 3
		if hi > lo {
			// unsigned distances are exact even for a wide range
			n, ok := MulDiv(uint64(v)-uint64(lo), 7, uint64(hi)-uint64(lo))
			if ok {
				idx = int(n)
			}
		}
		out += sparkRunes[idx]
	}
	return out
}
