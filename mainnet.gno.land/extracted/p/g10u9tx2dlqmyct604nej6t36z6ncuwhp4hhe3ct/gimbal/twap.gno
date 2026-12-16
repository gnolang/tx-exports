package gimbal

import "errors"

func ComputeTwapTick(c []int64, window uint32) (int32, error) {
	if len(c) != 2 || window == 0 {
		return 0, errors.New("need two observations and a positive window")
	}
	w := uint64(window)
	if c[1] >= c[0] {
		q := (uint64(c[1])-uint64(c[0]))/w
		if q > 1<<31-1 { return 0, errOverflow }
		return int32(q), nil
	}
	d := uint64(c[0])-uint64(c[1])
	q := d/w
	if d%w != 0 { q++ }
	if q > 1<<31 { return 0, errOverflow }
	return int32(-int64(q)), nil
}

func CheckRebalanceSafety(spot, twap, maxDeviation int32, last, now, cooldown int64) error {
	d := int64(spot)-int64(twap)
	if d < 0 { d = -d }
	if d > int64(maxDeviation) { return errors.New("spot exceeds TWAP deviation") }
	if cooldown < 0 || now < last || uint64(now)-uint64(last) < uint64(cooldown) {
		return errors.New("rebalance cooldown")
	}
	return nil
}

func MinSwapOutFromTwap(n int64, dir bool, tick int32, pool, router, slip uint32) (int64, error) {
	if slip > 10000 { return 0, errFees }
	p, e := TickToSqrtPriceX96(tick)
	if e != nil { return 0, e }
	v, e := quote(n, dir, p, pool, router)
	if e != nil { return 0, e }
	v, e = MulDiv(v, U256FromUint64(uint64(10000-slip)), U256FromUint64(10000))
	if e != nil { return 0, e }
	return v.ToInt64()
}
