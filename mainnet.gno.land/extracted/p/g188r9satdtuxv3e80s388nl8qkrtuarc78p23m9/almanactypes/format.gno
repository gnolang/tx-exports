package almanactypes

import "strconv"

// pow10 tables for the supported decimal range 0..6.
var pow10 = [...]int64{1, 10, 100, 1000, 10000, 100000, 1000000}

// FormatScaled renders a scaled integer as an exact decimal string with no
// floating point: physical = value / 10^decimal. decimal is the only
// scale and must be within 0..6 (the realm validates it at registration;
// out-of-range input is clamped defensively so Render can never panic on
// malformed state).
//
// FormatScaled(1234, 0) == "1234"
// FormatScaled(1234, 1) == "123.4"
// FormatScaled(-5, 1)   == "-0.5"
// FormatScaled(-1234, 2) == "-12.34"
func FormatScaled(value, decimal int64) string {
	if decimal < 0 {
		decimal = 0
	}
	if decimal > 6 {
		decimal = 6
	}
	neg := false
	av := value
	if av < 0 {
		neg = true
		av = -av
	}
	div := pow10[decimal]
	whole := av / div
	frac := av % div
	if decimal == 0 {
		if neg {
			return "-" + strconv.FormatInt(whole, 10)
		}
		return strconv.FormatInt(whole, 10)
	}
	fracStr := strconv.FormatInt(frac, 10)
	for int64(len(fracStr)) < decimal {
		fracStr = "0" + fracStr
	}
	sign := ""
	if neg {
		sign = "-"
	}
	return sign + strconv.FormatInt(whole, 10) + "." + fracStr
}
