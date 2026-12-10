package chart

import (
	"math"
	"strconv"
	"strings"
)

// niceTicks picks round tick values covering [lo, hi]: steps of 1, 2, 2.5
// or 5 times a power of ten, about n of them.
func niceTicks(lo, hi float64, n int) (ticks []float64, min, max float64) {
	if n < 2 {
		n = 2
	}
	if hi < lo {
		lo, hi = hi, lo
	}
	if hi == lo {
		if hi == 0 {
			hi = 1
		} else if hi > 0 {
			lo = 0
		} else {
			hi = 0
		}
	}
	// The tightest round step that covers the range in at most n+1
	// intervals: 0..41 gets 0..50 in steps of 10, not 0..60 in steps of 20.
	raw := (hi - lo) / float64(n+1)
	pow := math.Pow(10, math.Floor(math.Log10(raw)))
	step := 0.0
	for _, m := range []float64{1, 2, 2.5, 5, 10, 20} {
		cand := m * pow
		if math.Ceil(hi/cand)-math.Floor(lo/cand) <= float64(n+1) {
			step = cand
			break
		}
	}
	if step == 0 {
		step = niceStep((hi - lo) / float64(n))
	}
	min = math.Floor(lo/step) * step
	max = math.Ceil(hi/step) * step
	if max == min {
		max = min + step
	}
	for v := min; v <= max+step/2; v += step {
		// Snap to the step grid, so 0.30000000000000004 shows as 0.3.
		ticks = append(ticks, math.Round(v/step)*step)
		if len(ticks) > 20 {
			break
		}
	}
	return ticks, min, max
}

func niceStep(raw float64) float64 {
	if raw <= 0 || math.IsInf(raw, 0) || math.IsNaN(raw) {
		return 1
	}
	exp := math.Floor(math.Log10(raw))
	pow := math.Pow(10, exp)
	f := raw / pow
	switch {
	case f <= 1:
		f = 1
	case f <= 2:
		f = 2
	case f <= 2.5:
		f = 2.5
	case f <= 5:
		f = 5
	default:
		f = 10
	}
	return f * pow
}

// Format says how values are written on axes, labels and in the alt text.
type Format int

const (
	// Compact writes 1.2k, 3.4M (the default).
	Compact Format = iota
	// Integer writes whole numbers with separators: 1,234,567.
	Integer
	// Decimal writes up to two decimals: 3.14.
	Decimal
	// Percent writes values as percentages of 1: 0.25 → 25%.
	Percent
)

// formatValue writes v in the format, with the prefix and suffix around it.
func formatValue(v float64, f Format, prefix, suffix string) string {
	var s string
	switch f {
	case Integer:
		s = groupInt(int64(math.Round(v)))
	case Decimal:
		s = trimFloat(v, 2)
	case Percent:
		s = trimFloat(v*100, 1) + "%"
	default:
		s = compact(v)
	}
	return prefix + s + suffix
}

func compact(v float64) string {
	neg := v < 0
	if neg {
		v = -v
	}
	units := []string{"", "k", "M", "B", "T"}
	i := 0
	for v >= 999.95 && i < len(units)-1 {
		v /= 1000
		i++
	}
	var s string
	if i == 0 {
		s = trimFloat(v, 2)
	} else {
		s = trimFloat(v, 1) + units[i]
	}
	if neg && s != "0" {
		s = "-" + s
	}
	return s
}

// trimFloat writes v with at most d decimals and no trailing zeros.
func trimFloat(v float64, d int) string {
	s := strconv.FormatFloat(v, 'f', d, 64)
	if strings.Contains(s, ".") {
		s = strings.TrimRight(strings.TrimRight(s, "0"), ".")
	}
	if s == "-0" {
		s = "0"
	}
	return s
}

func groupInt(n int64) string {
	neg := n < 0
	if neg {
		n = -n
	}
	s := strconv.FormatInt(n, 10)
	var b strings.Builder
	pre := len(s) % 3
	if pre > 0 {
		b.WriteString(s[:pre])
	}
	for i := pre; i < len(s); i += 3 {
		if b.Len() > 0 {
			b.WriteByte(',')
		}
		b.WriteString(s[i : i+3])
	}
	if neg {
		return "-" + b.String()
	}
	return b.String()
}

// clean replaces NaN and infinities, which have no place on a chart, by 0.
func clean(v float64) float64 {
	if math.IsNaN(v) || math.IsInf(v, 0) {
		return 0
	}
	return v
}

// downsample merges values into at most max buckets (max is at least 2),
// averaging each bucket, or adding it up when sum is set. A bucket is
// labeled with its last label. It keeps long series within the gas and
// size budget of a page view.
func downsample(labels []string, values [][]float64, max int, add bool) ([]string, [][]float64) {
	if max < 2 {
		max = 2
	}
	n := len(labels)
	if n <= max {
		return labels, values
	}
	outLabels := make([]string, max)
	out := make([][]float64, len(values))
	for s := range values {
		out[s] = make([]float64, max)
	}
	for b := 0; b < max; b++ {
		start := b * n / max
		end := (b + 1) * n / max
		if end <= start {
			end = start + 1
		}
		outLabels[b] = labels[end-1]
		for s, vs := range values {
			total, cnt := 0.0, 0
			for i := start; i < end && i < len(vs); i++ {
				total += clean(vs[i])
				cnt++
			}
			if cnt > 0 && !add {
				out[s][b] = total / float64(cnt)
			} else {
				out[s][b] = total
			}
		}
	}
	return outLabels, out
}
