package gimbal

import "errors"

const MinTick int32 = -887272
const MaxTick int32 = 887272

var errRange = errors.New("invalid price, range or amount")
var errFees = errors.New("invalid fee or slippage")

// Low and high limbs of the Q128 reciprocal factors, indexed by tick bit.
var factors = [20][2]uint64{
	{0xaa2d162d1a594001, 0xfffcb933bd6fad37}, {0x59a46990580e213a, 0xfff97272373d4132},
	{0xef12357cf3c7fdcc, 0xfff2e50f5f656932}, {0x1c3624eaa0941cd0, 0xffe5caca7e10e4e6},
	{0xc9db58835c926644, 0xffcb9843d60f6159}, {0x472e6896dfb254c0, 0xff973b41fa98c081},
	{0x43ec78b326b52861, 0xff2ea16466c96a38}, {0x11c461f1969c3053, 0xfe5dee046a99a2a8},
	{0xdcffc83b479aa3a4, 0xfcbe86c7900a88ae}, {0x6f2b074cf7815e54, 0xf987a7253ac41317},
	{0x940c7a398e4b70f3, 0xf3392b0822b70005}, {0x43b29c7fa6e889d9, 0xe7159475a2c29b74},
	{0x845ad8f792aa5825, 0xd097f3bdfd2022b8}, {0x8a65dc1f90e061e5, 0xa9f746462d870fdf},
	{0x90bb3df62baf32f7, 0x70d869a156d2a1b8}, {0x81231505542fcfa6, 0x31be135f97d08fd9},
	{0xc677de54f3e99bc9, 0x09aa508b5b7a84e1}, {0x6699c329225ee604, 0x005d6af8dedb8119},
	{0x1ea926041bedfe98, 0x00002216e584f5fa}, {0x91f7dc42444e8fa2, 0x00000000048a1703},
}

func TickToSqrtPriceX96(tick int32) (U256, error) {
	if tick < MinTick || tick > MaxTick { return U256{}, errRange }
	n := tick
	if n < 0 { n = -n }
	r := OneU256().Lsh(128)
	for i := 0; n != 0; i++ {
		if n&1 != 0 {
			f := factors[i]
			p := Mul512(r, U256{[4]uint64{f[0], f[1]}})
			r = U256{[4]uint64{p[2], p[3], p[4], p[5]}}
		}
		n >>= 1
	}
	if tick > 0 {
		m := ^uint64(0)
		r, _, _ = DivMod(U256{[4]uint64{m, m, m, m}}, r)
	}
	q := r.Rsh(32)
	if uint32(r.d[0]) != 0 { q = q.MustAdd(OneU256()) }
	return q, nil
}

func priceOK(p U256) bool {
	return !p.IsZero() && p.d[3] == 0 && p.d[2]>>32 == 0
}
func rangeOK(p, a, b U256) bool {
	return priceOK(p) && !a.IsZero() && a.Lt(b) && priceOK(b)
}
func minU(a, b U256) U256 {
	if a.Lt(b) { return a }
	return b
}

// Mint costs round up. Burn proceeds round down.
func amounts(p, a, b, l U256, up bool) (int64, int64, error) {
	if !rangeOK(p, a, b) { return 0, 0, errRange }
	at := p
	if at.Lt(a) { at = a }
	if at.Gt(b) { at = b }

	var x, y U256
	if at.Lt(b) {
		prod := Mul512(l, b.MustSub(at))
		var shifted [8]uint64
		for i := 1; i < 8; i++ {
			shifted[i] = prod[i-1] << 32
			if i >= 2 { shifted[i] |= prod[i-2] >> 32 }
		}
		tmp, r, e := divWide(shifted, b)
		if e != nil { return 0, 0, e }
		q, s, _ := DivMod(tmp, at)
		x = q
		if up && (!r.IsZero() || !s.IsZero()) {
			var carry bool
			x, carry = x.Add(OneU256())
			if carry { return 0, 0, errOverflow }
		}
	}
	var err error
	if up {
		y, err = MulDivRoundingUp(l, at.MustSub(a), Q96())
	} else {
		y, err = MulDiv(l, at.MustSub(a), Q96())
	}
	if err != nil { return 0, 0, err }
	v, e := x.ToInt64()
	if e != nil { return 0, 0, e }
	w, e := y.ToInt64()
	return v, w, e
}

func AmountsForLiquidity(p, a, b, l U256) (int64, int64, error) {
	return amounts(p, a, b, l, false)
}

// amount*a fits in 223 bits. Keep the full second product until division.
func liquidity0(amount int64, a, b U256) (U256, error) {
	k, _ := MulDiv(U256FromInt64(amount), a, OneU256())
	return MulDiv(k, b, b.MustSub(a).Lsh(96))
}

// In a two-sided range token1 capacity fits 159 bits. Saturation preserves
// the minimum and ordering when token0 alone exceeds 256 bits.
func capacity0(amount int64, a, b U256) U256 {
	v, e := liquidity0(amount, a, b)
	if e != nil {
		m := ^uint64(0)
		return U256{[4]uint64{m, m, m, m}}
	}
	return v
}
func capacity1(amount int64, a, b U256) U256 {
	v, _ := MulDiv(U256FromInt64(amount), Q96(), b.MustSub(a))
	return v
}
func LiquidityForAmounts(p, a, b U256, x, y int64) (U256, error) {
	if x < 0 || y < 0 || !rangeOK(p, a, b) { return U256{}, errRange }
	if p.Lte(a) { return liquidity0(x, a, b) }
	if p.Gte(b) { return capacity1(y, a, b), nil }
	return minU(capacity0(x, p, b), capacity1(y, a, p)), nil
}

func quoteRaw(n int64, forward bool, p U256) (U256, error) {
	if n < 0 || !priceOK(p) { return U256{}, errRange }
	v := U256FromInt64(n)
	if forward {
		k, _ := MulDiv(v, p, OneU256())
		return MulDiv(k, p, OneU256().Lsh(192))
	}
	// floor(floor(N/p)/p) = floor(N/(p*p)).
	q, _, _ := DivMod(v.Lsh(192), p)
	q, _, _ = DivMod(q, p)
	return q, nil
}
func ValueInToken0(x, y int64, p U256) (U256, error) {
	if x < 0 { return U256{}, errRange }
	q, e := quoteRaw(y, false, p)
	if e != nil { return U256{}, e }
	return q.MustAdd(U256FromInt64(x)), nil
}
func validFees(pool, router uint32) bool { return pool < 1000000 && router < 10000 }

func quote(n int64, forward bool, p U256, pool, router uint32) (U256, error) {
	if n < 0 || !validFees(pool, router) { return U256{}, errFees }
	effective, _ := MulDiv(U256FromInt64(n), U256FromUint64(uint64(1000000-pool)), U256FromUint64(1000000))
	input, _ := effective.ToInt64()
	gross, e := quoteRaw(input, forward, p)
	if e != nil { return U256{}, e }
	fee, _ := MulDiv(gross, U256FromUint64(uint64(router)), U256FromUint64(10000))
	return gross.MustSub(fee), nil
}

func OptimalRebalanceSwap(x, y int64, p, a, b U256, pool, router uint32) (bool, int64, int64, error) {
	if !rangeOK(p, a, b) || x < 0 || y < 0 { return false, 0, 0, errRange }
	if !validFees(pool, router) { return false, 0, 0, errFees }

	if p.Lte(a) || p.Gte(b) {
		dir := p.Gte(b)
		n, held := y, x
		if dir { n, held = x, y }
		v, e := quote(n, dir, p, pool, router)
		if e != nil { return dir, 0, 0, e }
		if v.Gt(U256FromInt64(maxI64-held)) { return dir, 0, 0, errOverflow }
		out, _ := v.ToInt64()
		return dir, n, out, nil
	}

	l0, l1 := capacity0(x, p, b), capacity1(y, a, p)
	dir := l0.Gt(l1)
	small, large, limit := l0, l1, y
	held := x
	if dir { small, large, limit, held = l1, l0, x, y }
	if small.Eq(large) { return dir, 0, 0, nil }
	threshold, _ := MulDivRoundingUp(large, OneU256(), U256FromUint64(500))
	if large.MustSub(small).Lt(threshold) { return dir, 0, 0, nil }

	lo, hi := int64(1), limit
	best, bestIn, bestOut := small, int64(0), int64(0)
	for step := 0; step < 24 && lo <= hi; step++ {
		mid := lo+(hi-lo)/2
		out, e := quote(mid, dir, p, pool, router)
		if e != nil { return dir, 0, 0, e }
		if out.Gt(U256FromInt64(maxI64-held)) {
			hi = mid-1
			continue
		}
		n, _ := out.ToInt64()
		post0, post1 := x, y
		if dir { post0, post1 = x-mid, y+n } else { post0, post1 = x+n, y-mid }
		c0, c1 := capacity0(post0, p, b), capacity1(post1, a, p)
		score := minU(c0, c1)
		if score.Gt(best) || (score.Eq(best) && mid < bestIn) {
			best, bestIn, bestOut = score, mid, n
		}
		if c0.Eq(c1) { break }
		if dir == c0.Gt(c1) {
			if mid == limit { break }
			lo = mid+1
		} else {
			hi = mid-1
		}
	}
	return dir, bestIn, bestOut, nil
}
