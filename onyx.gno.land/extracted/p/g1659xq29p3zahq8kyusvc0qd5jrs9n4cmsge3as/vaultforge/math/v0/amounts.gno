package math

import (
	"strconv"
	"strings"
)

// ParseAmount accepts canonical ASCII unsigned decimal base units only.
func ParseAmount(text string) int64 {
	if text == "" || len(text) > 19 || (len(text) > 1 && text[0] == '0') {
		panic("vaultmath: invalid amount syntax")
	}
	var result int64
	for i := 0; i < len(text); i++ {
		if text[i] < '0' || text[i] > '9' {
			panic("vaultmath: invalid amount syntax")
		}
		digit := int64(text[i] - '0')
		if result > (MaxAmount-digit)/10 {
			panic("vaultmath: amount overflow")
		}
		result = result*10 + digit
	}
	return result
}

func scale(decimals int) int64 {
	if decimals < 0 || decimals > 18 {
		panic("vaultmath: unsupported decimals")
	}
	var result int64 = 1
	for i := 0; i < decimals; i++ {
		result *= 10
	}
	return result
}

// ParseUnits performs exact decimal-text conversion; excess precision is an
// error even when the excess digits are zero. It never passes through a float.
func ParseUnits(text string, decimals int) int64 {
	unit := scale(decimals)
	// Bound input length before splitting or allocating padding.
	if len(text) == 0 || len(text) > 38 {
		panic("vaultmath: invalid decimal syntax")
	}
	parts := strings.Split(text, ".")
	if len(parts) > 2 {
		panic("vaultmath: invalid decimal syntax")
	}
	whole := ParseAmount(parts[0])
	base := MulDivFloor(whole, unit, 1)
	if len(parts) == 1 {
		return base
	}
	fraction := parts[1]
	if len(fraction) == 0 || len(fraction) > decimals {
		panic("vaultmath: invalid decimal precision")
	}
	var fractional int64
	for i := 0; i < len(fraction); i++ {
		if fraction[i] < '0' || fraction[i] > '9' {
			panic("vaultmath: invalid decimal syntax")
		}
		fractional = fractional*10 + int64(fraction[i]-'0')
	}
	for i := len(fraction); i < decimals; i++ {
		fractional *= 10
	}
	return Add(base, fractional)
}

// FormatUnits emits all configured fractional digits, including trailing zeros.
func FormatUnits(amount int64, decimals int) string {
	nonnegative(amount)
	unit := scale(decimals)
	whole := strconv.FormatInt(amount/unit, 10)
	if decimals == 0 {
		return whole
	}
	fraction := strconv.FormatInt(amount%unit, 10)
	return whole + "." + strings.Repeat("0", decimals-len(fraction)) + fraction
}
