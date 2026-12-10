// Package ugnotfmt formats ugnot amounts as human-readable GNOT strings.
package ugnotfmt

import "strconv"

// FormatGNOT renders an amount in ugnot (1 GNOT = 1,000,000 ugnot) as a
// decimal string like "1.5 GNOT", "0.000001 GNOT" or "12 GNOT". Fractional
// trailing zeros are trimmed and negative amounts carry a leading "-".
func FormatGNOT(ugnot int64) string {
	sign := ""
	// Abs in uint64 so math.MinInt64 cannot overflow the negation.
	u := uint64(ugnot)
	if ugnot < 0 {
		sign = "-"
		u = uint64(-(ugnot + 1)) + 1
	}
	whole := u / 1_000_000
	frac := u % 1_000_000
	out := sign + strconv.FormatUint(whole, 10)
	if frac == 0 {
		return out + " GNOT"
	}
	// Six fixed digits, then trim trailing zeros.
	digits := []byte{'0', '0', '0', '0', '0', '0'}
	for i := 5; i >= 0 && frac > 0; i-- {
		digits[i] = byte('0' + frac%10)
		frac /= 10
	}
	end := len(digits)
	for end > 0 && digits[end-1] == '0' {
		end--
	}
	return out + "." + string(digits[:end]) + " GNOT"
}
