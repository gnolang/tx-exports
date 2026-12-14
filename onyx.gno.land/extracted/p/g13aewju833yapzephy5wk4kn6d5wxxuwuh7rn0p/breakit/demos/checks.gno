package demos

import "strconv"

const maxI64 = int64(9223372036854775807)
const minI64 = -maxI64 - 1

func allDigits(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

// CheckParseRoundTrip is broken when a string of 1 to 30 digits does
// not come back the same (leading zeros ignored) after ParseU64 then
// FormatU64. Other inputs are not valid attempts and count as held.
func CheckParseRoundTrip(input string) bool {
	if len(input) < 1 || len(input) > 30 || !allDigits(input) {
		return false
	}
	want := input
	for len(want) > 1 && want[0] == '0' {
		want = want[1:]
	}
	return FormatU64(ParseU64(input)) != want
}

// CheckAddReportsOverflow takes "a,b" (two base-10 int64 values). It is
// broken when AddI64 says the sum fit but the true sum is outside the
// int64 range.
func CheckAddReportsOverflow(input string) bool {
	comma := -1
	for i := 0; i < len(input); i++ {
		if input[i] == ',' {
			comma = i
			break
		}
	}
	if comma < 1 {
		return false
	}
	a, err1 := strconv.ParseInt(input[:comma], 10, 64)
	b, err2 := strconv.ParseInt(input[comma+1:], 10, 64)
	if err1 != nil || err2 != nil {
		return false
	}
	_, ok := AddI64(a, b)
	overflow := (b > 0 && a > maxI64-b) || (b < 0 && a < minI64-b)
	return ok && overflow
}

// CheckHexNeverCrashes runs DecodeHex. It never returns true by itself;
// the bounty is registered with "a crash counts as a break", so the
// rule breaks only if DecodeHex crashes.
func CheckHexNeverCrashes(input string) bool {
	DecodeHex(input)
	return false
}

// CheckB64RoundTrip is broken if standard base64 does not give back the
// exact input. It should never break: it is the honest control that
// shows bounties don't pay by accident.
func CheckB64RoundTrip(input string) bool {
	out, err := B64RoundTrip(input)
	return err != nil || out != input
}
