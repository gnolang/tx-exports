package types_v2

import (
	"math"
	"math/bits"
	"strconv"
	"strings"
)

// I128 is a deterministic signed 128-bit integer represented in sign-magnitude form
// using integer math/bits operations without floating-point arithmetic.
type I128 struct {
	Neg bool
	Mag U128
}

// I128Zero returns signed 0.
func I128Zero() I128 {
	return I128{}
}

// I128FromInt64 constructs an I128 from int64, handling math.MinInt64 safely.
func I128FromInt64(v int64) I128 {
	if v == 0 {
		return I128Zero()
	}
	if v == math.MinInt64 {
		return I128{Neg: true, Mag: U128{Lo: uint64(1) << 63}}
	}
	if v < 0 {
		return I128{Neg: true, Mag: U128{Lo: uint64(-v)}}
	}
	return I128{Neg: false, Mag: U128{Lo: uint64(v)}}
}

// I128FromUint64 constructs a non-negative I128 from uint64.
func I128FromUint64(v uint64) I128 {
	return I128{Neg: false, Mag: U128{Lo: v}}
}

// I128FromU128 constructs an I128 with canonicalized zero sign.
func I128FromU128(mag U128, neg bool) I128 {
	if mag.IsZero() {
		return I128Zero()
	}
	return I128{Neg: neg, Mag: mag}
}

// IsZero reports whether x == 0.
func (x I128) IsZero() bool {
	return x.Mag.IsZero()
}

// IsNeg reports whether x < 0.
func (x I128) IsNeg() bool {
	return !x.IsZero() && x.Neg
}

// IsPos reports whether x > 0.
func (x I128) IsPos() bool {
	return !x.IsZero() && !x.Neg
}

// Negate returns -x with canonical zero sign.
func (x I128) Negate() I128 {
	if x.IsZero() {
		return I128Zero()
	}
	return I128{Neg: !x.Neg, Mag: x.Mag}
}

// Abs returns the unsigned magnitude |x|.
func (x I128) Abs() U128 {
	return x.Mag
}

// Cmp compares two signed 128-bit integers (-1, 0, +1).
func (x I128) Cmp(y I128) int {
	if x.IsZero() && y.IsZero() {
		return 0
	}
	xNeg := x.IsNeg()
	yNeg := y.IsNeg()
	if xNeg != yNeg {
		if xNeg {
			return -1
		}
		return 1
	}
	c := x.Mag.Cmp(y.Mag)
	if xNeg {
		return -c
	}
	return c
}

// Add computes x + y, returning (sum, ok) where ok=false signals 128-bit overflow.
func (x I128) Add(y I128) (I128, bool) {
	if x.IsZero() {
		return I128FromU128(y.Mag, y.Neg), true
	}
	if y.IsZero() {
		return I128FromU128(x.Mag, x.Neg), true
	}
	if x.Neg == y.Neg {
		sum, ov := x.Mag.Add(y.Mag)
		if ov {
			return I128{}, false
		}
		return I128FromU128(sum, x.Neg), true
	}
	cmp := x.Mag.Cmp(y.Mag)
	if cmp == 0 {
		return I128Zero(), true
	}
	if cmp > 0 {
		diff, _ := x.Mag.Sub(y.Mag)
		return I128FromU128(diff, x.Neg), true
	}
	diff, _ := y.Mag.Sub(x.Mag)
	return I128FromU128(diff, y.Neg), true
}

// Sub computes x - y, returning (diff, ok) where ok=false signals 128-bit overflow.
func (x I128) Sub(y I128) (I128, bool) {
	return x.Add(y.Negate())
}

// MulUint64 computes x * y with signed 128-bit overflow detection.
func (x I128) MulUint64(y uint64) (I128, bool) {
	if x.IsZero() || y == 0 {
		return I128Zero(), true
	}
	loHi, loLo := bits.Mul64(x.Mag.Lo, y)
	hiHi, hiLo := bits.Mul64(x.Mag.Hi, y)
	if hiHi != 0 {
		return I128{}, false
	}
	finalHi, carry := bits.Add64(hiLo, loHi, 0)
	if carry != 0 {
		return I128{}, false
	}
	return I128FromU128(U128{Hi: finalHi, Lo: loLo}, x.Neg), true
}

// MulInt64 computes x * y for any int64 (including math.MinInt64) with overflow detection.
func (x I128) MulInt64(y int64) (I128, bool) {
	if x.IsZero() || y == 0 {
		return I128Zero(), true
	}
	var absY uint64
	if y == math.MinInt64 {
		absY = uint64(1) << 63
	} else if y < 0 {
		absY = uint64(-y)
	} else {
		absY = uint64(y)
	}
	magProd, ok := I128{Mag: x.Mag}.MulUint64(absY)
	if !ok {
		return I128{}, false
	}
	outNeg := x.Neg != (y < 0)
	return I128FromU128(magProd.Mag, outNeg), true
}

// Div64 divides x by a non-zero uint64 divisor d, truncating toward zero.
func (x I128) Div64(d uint64) (I128, uint64) {
	if d == 0 {
		panic("astrooracle/types_v2: division by zero")
	}
	q, r := x.Mag.Div64(d)
	return I128FromU128(q, x.Neg), r
}

// Int64 converts x to int64 if it lies in [math.MinInt64, math.MaxInt64].
func (x I128) Int64() (int64, bool) {
	if x.IsZero() {
		return 0, true
	}
	if x.Mag.Hi != 0 {
		return 0, false
	}
	if !x.Neg {
		if x.Mag.Lo > uint64(math.MaxInt64) {
			return 0, false
		}
		return int64(x.Mag.Lo), true
	}
	minMag := uint64(1) << 63
	if x.Mag.Lo > minMag {
		return 0, false
	}
	if x.Mag.Lo == minMag {
		return math.MinInt64, true
	}
	return -int64(x.Mag.Lo), true
}

// String formats x as a base-10 signed decimal string.
func (x I128) String() string {
	if x.IsZero() {
		return "0"
	}
	const chunkBase uint64 = 1000000000 // 1e9
	cur := x.Mag
	var chunks []uint64
	for !cur.IsZero() {
		q, r := cur.Div64(chunkBase)
		chunks = append(chunks, r)
		cur = q
	}
	var b strings.Builder
	if x.Neg {
		b.WriteByte('-')
	}
	b.WriteString(strconv.FormatUint(chunks[len(chunks)-1], 10))
	for i := len(chunks) - 2; i >= 0; i-- {
		s := strconv.FormatUint(chunks[i], 10)
		for pad := 9 - len(s); pad > 0; pad-- {
			b.WriteByte('0')
		}
		b.WriteString(s)
	}
	return b.String()
}
