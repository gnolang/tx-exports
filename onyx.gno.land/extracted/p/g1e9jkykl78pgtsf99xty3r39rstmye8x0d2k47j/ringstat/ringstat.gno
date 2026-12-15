// Package ringstat provides a deterministic, fixed-capacity ring buffer of
// int64 sensor samples (milli-units) with overflow-safe summary statistics,
// fixed-point EWMA smoothing, and Unicode block sparkline rendering.
package ringstat

import (
	"strconv"
	"strings"
)

const (
	// DefaultAlphaNum and DefaultAlphaDen configure the default EWMA smoothing
	// factor alpha = 1/4 (0.25).
	DefaultAlphaNum int64 = 1
	DefaultAlphaDen int64 = 4

	maxAlphaDen int64  = 10000
	ewmaScale   int64  = 1024
	maxInt64    int64  = 1<<63 - 1
	maxUint64   uint64 = ^uint64(0)
)

var sparkBlocks = [8]rune{'▁', '▂', '▃', '▄', '▅', '▆', '▇', '█'}

// Sample represents a single sensor reading in milli-units paired with its
// block timestamp in Unix seconds.
type Sample struct {
	Value     int64
	Timestamp int64
}

// Buffer is a fixed-capacity circular buffer of Sample values with incremental
// fixed-point EWMA tracking and overflow-safe window statistics.
type Buffer struct {
	samples    []Sample
	capacity   int
	head       int
	totalCount uint64

	alphaNum int64
	alphaDen int64

	// Exact EWMA value is ewmaInt + ewmaFrac/ewmaScale, with 0 <= ewmaFrac < ewmaScale.
	ewmaInt  int64
	ewmaFrac int64
	hasEWMA  bool
}

// New creates a ring buffer with the given positive capacity and default EWMA
// smoothing factor (alpha = 1/4).
func New(capacity int) *Buffer {
	return NewWithAlpha(capacity, DefaultAlphaNum, DefaultAlphaDen)
}

// NewWithAlpha creates a ring buffer with explicit EWMA smoothing factor
// alpha = alphaNum / alphaDen (requiring 0 < alphaNum <= alphaDen <= 10000).
func NewWithAlpha(capacity int, alphaNum, alphaDen int64) *Buffer {
	if capacity <= 0 {
		panic("ringstat: capacity must be positive")
	}
	if alphaDen <= 0 || alphaDen > maxAlphaDen {
		panic("ringstat: alphaDen must be in (0, 10000]")
	}
	if alphaNum <= 0 || alphaNum > alphaDen {
		panic("ringstat: alphaNum must be in (0, alphaDen]")
	}
	return &Buffer{
		capacity: capacity,
		alphaNum: alphaNum,
		alphaDen: alphaDen,
	}
}

// Cap returns the maximum number of samples retained in the ring buffer.
func (b *Buffer) Cap() int {
	return b.capacity
}

// Count returns the number of samples currently stored (0 <= Count <= Cap).
func (b *Buffer) Count() int {
	return len(b.samples)
}

// TotalCount returns the total number of samples pushed since creation,
// including samples overwritten after wraparound.
func (b *Buffer) TotalCount() uint64 {
	return b.totalCount
}

// Push appends a sample to the ring buffer, overwriting the oldest sample when
// full, and updates the incremental fixed-point EWMA.
func (b *Buffer) Push(value, timestamp int64) {
	s := Sample{Value: value, Timestamp: timestamp}
	if len(b.samples) < b.capacity {
		b.samples = append(b.samples, s)
	} else {
		b.samples[b.head] = s
		b.head = (b.head + 1) % b.capacity
	}
	b.totalCount++
	b.updateEWMA(value)
}

func (b *Buffer) updateEWMA(val int64) {
	if !b.hasEWMA {
		b.ewmaInt = val
		b.ewmaFrac = 0
		b.hasEWMA = true
		return
	}

	uN := uint64(b.alphaNum)
	uD := uint64(b.alphaDen)
	uS := uint64(ewmaScale)

	if val > b.ewmaInt {
		// Exact positive distance: val - (ewmaInt + ewmaFrac/S)
		// = (mag - 1) + (S - ewmaFrac)/S, where mag = uint64(val) - uint64(ewmaInt) >= 1.
		mag := uint64(val) - uint64(b.ewmaInt)
		whole := mag - 1
		frac := uS - uint64(b.ewmaFrac)

		q := whole / uD
		r := whole % uD
		num := uN * (r*uS + frac)
		deltaFracTotal := num / uD

		addInt := uN*q + deltaFracTotal/uS
		addFrac := deltaFracTotal % uS

		newFrac := uint64(b.ewmaFrac) + addFrac
		if newFrac >= uS {
			newFrac -= uS
			addInt++
		}
		b.ewmaInt = int64(uint64(b.ewmaInt) + addInt)
		b.ewmaFrac = int64(newFrac)
		return
	}

	// val <= b.ewmaInt: exact non-negative downward distance is
	// (ewmaInt + ewmaFrac/S) - val = mag + ewmaFrac/S.
	mag := uint64(b.ewmaInt) - uint64(val)
	if mag == 0 && b.ewmaFrac == 0 {
		return
	}

	q := mag / uD
	r := mag % uD
	num := uN * (r*uS + uint64(b.ewmaFrac))
	deltaFracTotal := num / uD

	subInt := uN*q + deltaFracTotal/uS
	subFrac := deltaFracTotal % uS

	curFrac := uint64(b.ewmaFrac)
	if curFrac >= subFrac {
		b.ewmaFrac = int64(curFrac - subFrac)
	} else {
		b.ewmaFrac = int64(curFrac + uS - subFrac)
		subInt++
	}
	b.ewmaInt = int64(uint64(b.ewmaInt) - subInt)
}

// Latest returns the most recently pushed sample, or (zero, false) if empty.
func (b *Buffer) Latest() (Sample, bool) {
	n := len(b.samples)
	if n == 0 {
		return Sample{}, false
	}
	if n < b.capacity {
		return b.samples[n-1], true
	}
	idx := (b.head + b.capacity - 1) % b.capacity
	return b.samples[idx], true
}

// Min returns the minimum sample value currently in the buffer.
func (b *Buffer) Min() (int64, bool) {
	if len(b.samples) == 0 {
		return 0, false
	}
	minVal := b.samples[0].Value
	for i := 1; i < len(b.samples); i++ {
		if b.samples[i].Value < minVal {
			minVal = b.samples[i].Value
		}
	}
	return minVal, true
}

// Max returns the maximum sample value currently in the buffer.
func (b *Buffer) Max() (int64, bool) {
	if len(b.samples) == 0 {
		return 0, false
	}
	maxVal := b.samples[0].Value
	for i := 1; i < len(b.samples); i++ {
		if b.samples[i].Value > maxVal {
			maxVal = b.samples[i].Value
		}
	}
	return maxVal, true
}

// Mean computes the exact truncated-toward-zero integer arithmetic mean of all
// samples currently in the buffer without signed int64 overflow.
func (b *Buffer) Mean() (int64, bool) {
	count := len(b.samples)
	if count == 0 {
		return 0, false
	}
	n := int64(count)
	var q, r int64
	for i := 0; i < count; i++ {
		v := b.samples[i].Value
		q += v / n
		r += v % n
		if r >= n {
			q++
			r -= n
		} else if r <= -n {
			q--
			r += n
		}
	}
	if q > 0 && r < 0 {
		q--
	} else if q < 0 && r > 0 {
		q++
	}
	return q, true
}

// EWMA returns the current fixed-point exponentially weighted moving average
// rounded to the nearest int64 milli-unit.
func (b *Buffer) EWMA() (int64, bool) {
	if !b.hasEWMA {
		return 0, false
	}
	if b.ewmaFrac >= ewmaScale/2 && b.ewmaInt < maxInt64 {
		return b.ewmaInt + 1, true
	}
	return b.ewmaInt, true
}

// Slice returns a copy of the last n samples in chronological order
// (oldest to newest). If n <= 0 or the buffer is empty, it returns nil.
// If n exceeds Count(), all stored samples are returned.
func (b *Buffer) Slice(n int) []Sample {
	count := len(b.samples)
	if count == 0 || n <= 0 {
		return nil
	}
	if n > count {
		n = count
	}
	out := make([]Sample, n)
	startOffset := count - n
	if count < b.capacity {
		for i := 0; i < n; i++ {
			out[i] = b.samples[startOffset+i]
		}
		return out
	}
	for i := 0; i < n; i++ {
		idx := (b.head + startOffset + i) % b.capacity
		out[i] = b.samples[idx]
	}
	return out
}

// Sparkline renders the last n samples as a Unicode block chart using
// ▁▂▃▄▅▆▇█. Returns "" if empty or n <= 0. When all samples in the window are
// equal, renders a flat mid-level line using '▄'.
func (b *Buffer) Sparkline(n int) string {
	samples := b.Slice(n)
	if len(samples) == 0 {
		return ""
	}

	minVal := samples[0].Value
	maxVal := samples[0].Value
	for i := 1; i < len(samples); i++ {
		v := samples[i].Value
		if v < minVal {
			minVal = v
		}
		if v > maxVal {
			maxVal = v
		}
	}

	var sb strings.Builder
	if minVal == maxVal {
		for i := 0; i < len(samples); i++ {
			sb.WriteRune(sparkBlocks[3])
		}
		return sb.String()
	}

	span := uint64(maxVal) - uint64(minVal)
	const levels uint64 = 7
	safeMulLimit := maxUint64 / levels

	for i := 0; i < len(samples); i++ {
		offset := uint64(samples[i].Value) - uint64(minVal)
		var bucket uint64
		if span <= safeMulLimit {
			// Round to nearest bucket: (offset*7 + span/2) / span, guarded against overflow.
			prod := offset * levels
			half := span / 2
			if prod <= maxUint64-half {
				bucket = (prod + half) / span
			} else {
				bucket = prod / span
			}
		} else {
			step := span / levels
			bucket = offset / step
		}
		if bucket > levels {
			bucket = levels
		}
		sb.WriteRune(sparkBlocks[bucket])
	}
	return sb.String()
}

// FormatMilli formats a signed milli-unit integer as a fixed 3-decimal string
// (e.g. 23450 -> "23.450", -50 -> "-0.050", 0 -> "0.000"), safely handling
// math.MinInt64 without overflow.
func FormatMilli(v int64) string {
	neg := v < 0
	var mag uint64
	if neg {
		// In two's complement, uint64(-v) equals the exact magnitude even for MinInt64.
		mag = uint64(-v)
	} else {
		mag = uint64(v)
	}
	whole := mag / 1000
	frac := mag % 1000

	var sb strings.Builder
	if neg {
		sb.WriteByte('-')
	}
	sb.WriteString(strconv.FormatUint(whole, 10))
	sb.WriteByte('.')
	if frac < 10 {
		sb.WriteString("00")
	} else if frac < 100 {
		sb.WriteByte('0')
	}
	sb.WriteString(strconv.FormatUint(frac, 10))
	return sb.String()
}
