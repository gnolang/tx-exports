package gimbal

import (
	"errors"
	"math/bits"
	"strconv"
)

type U256 struct { d [4]uint64 }

const maxI64 = int64(1<<63 - 1)

var errOverflow = errors.New("integer overflow")
var errDivision = errors.New("division by zero")

func ZeroU256() U256 { return U256{} }
func U256FromUint64(v uint64) U256 { return U256{[4]uint64{v}} }
func OneU256() U256 { return U256FromUint64(1) }
func Q96() U256 { return U256{[4]uint64{0, 1<<32}} }

func U256FromInt64(v int64) U256 {
	if v < 0 { panic("negative unsigned integer") }
	return U256FromUint64(uint64(v))
}

func (u U256) IsZero() bool { return u == U256{} }
func (u U256) Cmp(b U256) int {
	for i := 3; i >= 0; i-- {
		if u.d[i] < b.d[i] { return -1 }
		if u.d[i] > b.d[i] { return 1 }
	}
	return 0
}
func (u U256) Eq(b U256) bool  { return u == b }
func (u U256) Lt(b U256) bool  { return u.Cmp(b) < 0 }
func (u U256) Gt(b U256) bool  { return u.Cmp(b) > 0 }
func (u U256) Lte(b U256) bool { return u.Cmp(b) <= 0 }
func (u U256) Gte(b U256) bool { return u.Cmp(b) >= 0 }

func (u U256) ToInt64() (int64, error) {
	if u.d[1]|u.d[2]|u.d[3] != 0 || u.d[0] > uint64(maxI64) {
		return 0, errOverflow
	}
	return int64(u.d[0]), nil
}

// The boolean reports carry or borrow.
func (u U256) Add(b U256) (U256, bool) {
	var c uint64
	for i := 0; i < 4; i++ { u.d[i], c = bits.Add64(u.d[i], b.d[i], c) }
	return u, c != 0
}
func (u U256) Sub(b U256) (U256, bool) {
	var c uint64
	for i := 0; i < 4; i++ { u.d[i], c = bits.Sub64(u.d[i], b.d[i], c) }
	return u, c != 0
}
func (u U256) MustAdd(b U256) U256 {
	v, carry := u.Add(b)
	if carry { panic("U256 addition overflow") }
	return v
}
func (u U256) MustSub(b U256) U256 {
	v, borrow := u.Sub(b)
	if borrow { panic("U256 subtraction underflow") }
	return v
}
func (u U256) Lsh(n uint) U256 {
	var v U256
	if n >= 256 { return v }
	k, s := int(n/64), n%64
	for i := k; i < 4; i++ {
		v.d[i] = u.d[i-k] << s
		if i > k && s != 0 { v.d[i] |= u.d[i-k-1] >> (64-s) }
	}
	return v
}
func (u U256) Rsh(n uint) U256 {
	var v U256
	if n >= 256 { return v }
	k, s := int(n/64), n%64
	for i := 0; i+k < 4; i++ {
		v.d[i] = u.d[i+k] >> s
		if i+k+1 < 4 && s != 0 { v.d[i] |= u.d[i+k+1] << (64-s) }
	}
	return v
}

func Mul512(a, b U256) (p [8]uint64) {
	for i := 0; i < 4; i++ {
		if a.d[i] == 0 { continue }
		var carry uint64
		for j := 0; j < 4; j++ {
			hi, lo := bits.Mul64(a.d[i], b.d[j])
			lo, c := bits.Add64(lo, p[i+j], 0)
			hi += c
			lo, c = bits.Add64(lo, carry, 0)
			p[i+j], carry = lo, hi+c
		}
		p[i+4] = carry
	}
	return
}

// Base-2^64 long division. Normalization bounds trial-digit corrections.
// The ninth dividend limb holds the shift carry.
func divWide(p [8]uint64, b U256) (q, r U256, err error) {
	n, m := 4, 8
	for n > 0 && b.d[n-1] == 0 { n-- }
	for m > 0 && p[m-1] == 0 { m-- }
	if n == 0 { return q, r, errDivision }
	if m < n {
		for i := 0; i < m; i++ { r.d[i] = p[i] }
		return q, r, nil
	}
	if n == 1 {
		var rem uint64
		for i := m-1; i >= 0; i-- {
			digit, next := bits.Div64(rem, p[i], b.d[0])
			if i < 4 {
				q.d[i] = digit
			} else if digit != 0 {
				return U256{}, U256{}, errOverflow
			}
			rem = next
		}
		return q, U256FromUint64(rem), nil
	}

	s := uint(bits.LeadingZeros64(b.d[n-1]))
	v := b.Lsh(s)
	var u [9]uint64
	var c uint64
	for i := 0; i < m; i++ {
		u[i] = p[i]<<s | c
		c = p[i] >> (64-s)
	}
	u[m] = c
	top := v.d[n-1]

	for j := m-n; j >= 0; j-- {
		high, low := u[j+n], u[j+n-1]
		var digit, rem, over uint64
		if high == top {
			digit = ^uint64(0)
			rem, over = bits.Add64(low, top, 0)
		} else {
			digit, rem = bits.Div64(high, low, top)
		}
		for over == 0 {
			h, l := bits.Mul64(digit, v.d[n-2])
			if h < rem || (h == rem && l <= u[j+n-2]) { break }
			digit--
			rem, over = bits.Add64(rem, top, 0)
		}
		var borrow uint64
		for i := 0; i < n; i++ {
			h, l := bits.Mul64(digit, v.d[i])
			l, carry := bits.Add64(l, borrow, 0)
			value, under := bits.Sub64(u[j+i], l, 0)
			u[j+i], borrow = value, h+carry+under
		}
		last, under := bits.Sub64(u[j+n], borrow, 0)
		u[j+n] = last
		if under != 0 {
			digit--
			var carry uint64
			for i := 0; i < n; i++ {
				u[j+i], carry = bits.Add64(u[j+i], v.d[i], carry)
			}
			u[j+n] += carry
		}
		if j < 4 {
			q.d[j] = digit
		} else if digit != 0 {
			return U256{}, U256{}, errOverflow
		}
	}
	for i := 0; i < n; i++ { r.d[i] = u[i] }
	return q, r.Rsh(s), nil
}

func DivMod(a, b U256) (U256, U256, error) {
	return divWide([8]uint64{a.d[0], a.d[1], a.d[2], a.d[3]}, b)
}
func MulDiv(a, b, denom U256) (U256, error) {
	q, _, err := divWide(Mul512(a, b), denom)
	return q, err
}
func MulDivRoundingUp(a, b, denom U256) (U256, error) {
	q, r, err := divWide(Mul512(a, b), denom)
	if err != nil || r.IsZero() { return q, err }
	q, carry := q.Add(OneU256())
	if carry { return U256{}, errOverflow }
	return q, nil
}

func ParseU256(s string) (U256, error) {
	var u U256
	if len(s) == 0 { return u, errors.New("empty integer") }
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return U256{}, errors.New("invalid decimal integer")
		}
		c := uint64(s[i]-'0')
		for j := 0; j < 4; j++ {
			h, l := bits.Mul64(u.d[j], 10)
			l, carry := bits.Add64(l, c, 0)
			u.d[j], c = l, h+carry
		}
		if c != 0 { return U256{}, errOverflow }
	}
	return u, nil
}
func (u U256) String() string {
	if u.IsZero() { return "0" }
	out := ""
	for !u.IsZero() {
		var rem uint64
		for i := 3; i >= 0; i-- {
			u.d[i], rem = bits.Div64(rem, u.d[i], 10)
		}
		out = strconv.FormatUint(rem, 10)+out
	}
	return out
}
func Sqrt(x U256) U256 {
	if x.IsZero() { return x }
	i := 3
	for x.d[i] == 0 { i-- }
	k := 64*i + bits.Len64(x.d[i])
	y := OneU256().Lsh(uint((k+1)/2))
	for {
		q, _, _ := DivMod(x, y)
		next := y.MustAdd(q).Rsh(1)
		if next.Gte(y) { return y }
		y = next
	}
}
