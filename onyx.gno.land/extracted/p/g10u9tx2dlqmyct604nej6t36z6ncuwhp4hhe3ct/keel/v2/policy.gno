package keel

type RangePolicy interface {
	Name() string
	Description() string
	ComputeRange(spotTick, twapTick, tickSpacing, curLower, curUpper int32) (int32, int32, bool)
}

func floorMultiple(v, s int64) int64 {
	q := v/s
	if v%s < 0 { q-- }
	return q*s
}
func AlignTickFloor(tick, spacing int32) int32 {
	if spacing <= 0 { panic("nonpositive tick spacing") }
	v := floorMultiple(int64(tick), int64(spacing))
	if v < -1<<31 { panic("aligned tick outside int32") }
	return int32(v)
}

type TightFeePolicy struct { HalfWidthTicks, TriggerPct int32 }
type WidePassivePolicy struct { HalfWidthTicks, TriggerPct int32 }
type DemoBandPolicy struct { HalfWidthTicks, TriggerPct int32 }
type AsymmetricTrendPolicy struct { HalfWidthTicks, SkewBps, TriggerPct int32 }

func (TightFeePolicy) Name() string        { return "tight-fee" }
func (WidePassivePolicy) Name() string     { return "wide-passive" }
func (AsymmetricTrendPolicy) Name() string { return "asymmetric-trend" }
func (DemoBandPolicy) Name() string        { return "demo-band" }

func (TightFeePolicy) Description() string { return "Concentrate liquidity near spot." }
func (WidePassivePolicy) Description() string { return "Use a wide range with infrequent recentering." }
func (AsymmetricTrendPolicy) Description() string { return "Extend the band in the direction of spot versus TWAP." }
func (DemoBandPolicy) Description() string { return "Use a narrow band for testnet demonstrations." }

func fallback(v, d int32) int32 {
	if v == 0 { return d }
	return v
}

func band(spot, twap, spacing, lo, hi, width, trigger, skew int32) (int32, int32, bool) {
	if spacing <= 0 || width <= 0 || trigger <= 0 || trigger > 100 ||
		skew < 5000 || skew >= 10000 || spot < MinTick || spot > MaxTick {
		return lo, hi, false
	}
	s, p := int64(spacing), int64(spot)
	if lo < hi {
		d := 2*p-int64(lo)-int64(hi)
		if d < 0 { d = -d }
		if 100*d < int64(trigger)*(int64(hi)-int64(lo)) { return lo, hi, false }
	}

	size := 2*int64(width)
	above := size/2
	if p-int64(twap) >= s { above = size*int64(skew)/10000 }
	if int64(twap)-p >= s { above = size-size*int64(skew)/10000 }

	l := floorMultiple(p-(size-above), s)
	h := -floorMultiple(-(p+above), s)
	min := -floorMultiple(-int64(MinTick), s)
	max := floorMultiple(int64(MaxTick), s)
	if l < min { l = min }
	if h > max { h = max }
	if h <= l { return lo, hi, false }
	return int32(l), int32(h), int32(l) != lo || int32(h) != hi
}

func (v TightFeePolicy) ComputeRange(p, t, s, l, h int32) (int32, int32, bool) {
	return band(p, t, s, l, h, fallback(v.HalfWidthTicks, 300), fallback(v.TriggerPct, 60), 5000)
}
func (v WidePassivePolicy) ComputeRange(p, t, s, l, h int32) (int32, int32, bool) {
	return band(p, t, s, l, h, fallback(v.HalfWidthTicks, 1800), fallback(v.TriggerPct, 85), 5000)
}
func (v DemoBandPolicy) ComputeRange(p, t, s, l, h int32) (int32, int32, bool) {
	return band(p, t, s, l, h, fallback(v.HalfWidthTicks, 120), fallback(v.TriggerPct, 50), 5000)
}
func (v AsymmetricTrendPolicy) ComputeRange(p, t, s, l, h int32) (int32, int32, bool) {
	return band(p, t, s, l, h, fallback(v.HalfWidthTicks, 600), fallback(v.TriggerPct, 65), fallback(v.SkewBps, 7000))
}

// VolatilityAdaptivePolicy widens the active tick band as spot diverges from TWAP.
type VolatilityAdaptivePolicy struct {
	MinHalfWidthTicks, MaxHalfWidthTicks, VolMultiplier, TriggerPct int32
}

func (VolatilityAdaptivePolicy) Name() string { return "volatility-adaptive" }
func (VolatilityAdaptivePolicy) Description() string {
	return "Widen the tick band automatically as spot diverges from TWAP."
}

func (v VolatilityAdaptivePolicy) ComputeRange(p, t, s, l, h int32) (int32, int32, bool) {
	minW := fallback(v.MinHalfWidthTicks, 300)
	maxW := fallback(v.MaxHalfWidthTicks, 1200)
	if maxW < minW {
		maxW = minW
	}
	mult := fallback(v.VolMultiplier, 6)
	trigger := fallback(v.TriggerPct, 60)

	dev := int64(p) - int64(t)
	if dev < 0 {
		dev = -dev
	}
	w := int64(minW) + dev*int64(mult)
	if w > int64(maxW) {
		w = int64(maxW)
	}
	if w < int64(minW) {
		w = int64(minW)
	}
	return band(p, t, s, l, h, int32(w), trigger, 5000)
}
