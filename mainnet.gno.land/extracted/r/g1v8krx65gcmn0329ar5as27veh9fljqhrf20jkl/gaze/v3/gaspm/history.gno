// Shared history for markets with different opening times and deadlines.
package gaspm

import (
	"strconv"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
)

var (
	history     = avl.NewTree()
	sampleCount int
)

// Each aligned interval of 1, 2, 4, ... observations is written once. There
// are fewer than two records per observation, independent of market count.
// Summing the two 128-bit halves separately leaves room for any int-sized
// number of samples, even if a sample is the maximum uint256.
type sampleBlock struct {
	High, Low *uint256.Uint
	Max, Min  *uint256.Uint
	Last      Observation
}

func blockKey(start, width int) string {
	return strconv.Itoa(start) + "/" + strconv.Itoa(width)
}

func blockAt(start, width int) *sampleBlock {
	return history.Get(blockKey(start, width)).(*sampleBlock)
}

func combine(left, right *sampleBlock) *sampleBlock {
	return &sampleBlock{
		High: math.Add(left.High, right.High),
		Low:  math.Add(left.Low, right.Low),
		Max:  math.Max(left.Max, right.Max),
		Min:  math.Min(left.Min, right.Min),
		Last: right.Last,
	}
}

func recordObservation(o Observation) {
	hi := new(uint256.Uint).Rsh(o.Value, 128)
	b := &sampleBlock{
		High: hi,
		Low:  math.Sub(o.Value, new(uint256.Uint).Lsh(hi, 128)),
		Max:  o.Value,
		Min:  o.Value,
		Last: o,
	}
	history.Set(blockKey(sampleCount, 1), b)
	sampleCount++
	for width := 1; width <= sampleCount/2 && sampleCount%(2*width) == 0; width *= 2 {
		start := sampleCount - 2*width
		b = combine(blockAt(start, width), b)
		history.Set(blockKey(start, 2*width), b)
	}
}

// Summarize [start, end) using logarithmically many complete blocks.
func intervalStats(start, end int) (int, *uint256.Uint, *uint256.Uint, *uint256.Uint) {
	if start >= end {
		return 0, zero(), zero(), zero()
	}
	count := end - start
	var total *sampleBlock
	for start < end {
		width := 1
		for width <= (end-start)/2 && start%(2*width) == 0 {
			width *= 2
		}
		next := blockAt(start, width)
		if total == nil {
			total = next
		} else {
			total = combine(total, next)
		}
		start += width
	}
	n := math.I64(int64(count))
	q, r := new(uint256.Uint).DivMod(total.High, n, zero())
	tail := math.Add(new(uint256.Uint).Lsh(r, 128), total.Low)
	avg := math.Add(new(uint256.Uint).Lsh(q, 128), math.Div(tail, n))
	return count, avg, total.Max.Clone(), total.Min.Clone()
}

// Heights and block times are nondecreasing. Find the first observation
// matching a monotone predicate, or the position after the final sample.
func firstSample(matches func(Observation) bool) int {
	lo, hi := 0, sampleCount
	for lo < hi {
		mid := lo + (hi-lo)/2
		if matches(blockAt(mid, 1).Last) {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	return lo
}

func endIndex(m *Market) int {
	if m.Resolved {
		return m.EndIndex
	}
	if nowUnix() < m.Deadline {
		return sampleCount
	}
	return firstSample(func(o Observation) bool { return o.Timestamp >= m.Deadline })
}

func latest(end int) *uint256.Uint {
	if end == 0 {
		return zero()
	}
	return blockAt(end-1, 1).Last.Value.Clone()
}

func metricsSince(m *Market) (int, *uint256.Uint, *uint256.Uint, *uint256.Uint) {
	return intervalStats(m.StartIndex, endIndex(m))
}

func windowMetrics(m *Market) (int, *uint256.Uint, *uint256.Uint, *uint256.Uint) {
	if m.Windowed {
		return metricsSince(m)
	}
	return rollingStats(m.Window, endIndex(m))
}

func rollingStats(n, end int) (int, *uint256.Uint, *uint256.Uint, *uint256.Uint) {
	if n <= 0 || n > WindowSize {
		n = WindowSize
	}
	if n > end {
		n = end
	}
	return intervalStats(end-n, end)
}
