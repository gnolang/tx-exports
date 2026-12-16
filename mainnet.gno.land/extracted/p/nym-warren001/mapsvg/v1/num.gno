package mapsvg

import "strconv"

// pairs holds every two-digit decimal string, "00" through "99".
const pairs = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899"

// num formats v in decimal. A map writes a few hundred coordinates, and
// strconv.Itoa runs as interpreted code costing tens of thousands of gas per
// call, so values below 10000 (every coordinate of a map up to 178 cells
// across) are sliced out of a constant instead.
func num(v int) string {
	switch {
	case v < 0:
		if v > -10000 {
			return "-" + num(-v)
		}
	case v < 10:
		return pairs[2*v+1 : 2*v+2]
	case v < 100:
		return pairs[2*v : 2*v+2]
	case v < 1000:
		h, r := v/100, v%100
		return pairs[2*h+1:2*h+2] + pairs[2*r:2*r+2]
	case v < 10000:
		h, r := v/100, v%100
		return pairs[2*h:2*h+2] + pairs[2*r:2*r+2]
	}
	return strconv.Itoa(v)
}

// frac formats v/1000 for v in [0, 1000], as SVG keyTimes and keyPoints
// want: "0", ".25", "1".
func frac(v int) string {
	switch {
	case v <= 0:
		return "0"
	case v >= 1000:
		return "1"
	}
	s := "." + pairs[2*(v/10):2*(v/10)+2] + pairs[2*(v%10)+1:2*(v%10)+2]
	// Trim trailing zeros: ".500" reads better as ".5".
	for s[len(s)-1] == '0' {
		s = s[:len(s)-1]
	}
	return s
}

// tenths formats v/10 with one decimal, e.g. 42 → "4.2".
func tenths(v int) string {
	if v < 0 {
		v = 0
	}
	return num(v/10) + "." + pairs[2*(v%10)+1:2*(v%10)+2]
}
