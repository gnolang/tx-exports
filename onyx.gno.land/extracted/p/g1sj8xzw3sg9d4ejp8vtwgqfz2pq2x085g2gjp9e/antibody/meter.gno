package antibody

import (
	"chain/runtime"
	"strconv"
)

// MaxWindowBlocks bounds a meter's window, and so its bucket count and the
// gas of each check (FR-G-23).
const MaxWindowBlocks = 256

type bucket struct {
	height int64
	sum    int64
}

// Meter is a rolling-window counter (FR-G-22). The adopting realm calls Add
// inside a guarded function; when the guard exits, a window sum above the
// limit rejects the call with RATE. Because a rejected call reverts, its own
// Add is undone too.
type Meter struct {
	id      string
	window  int64
	limit   int64
	enabled bool
	buckets []bucket // ascending heights, one per block with activity
}

// Meter registers and returns a meter over the last windowBlocks blocks.
func (s *Shield) Meter(id string, windowBlocks, limit int64) *Meter {
	mustSlug(id)
	if windowBlocks < 1 || windowBlocks > MaxWindowBlocks {
		panic("antibody: windowBlocks must be 1.." + strconv.Itoa(MaxWindowBlocks))
	}
	if limit < 0 {
		panic("antibody: negative meter limit")
	}
	if s.findMeter(id) != nil || s.findInvariant(id) != nil {
		panic("antibody: duplicate check id " + id)
	}
	m := &Meter{id: id, window: windowBlocks, limit: limit, enabled: true}
	s.meters = append(s.meters, m)
	return m
}

// Add records amount (>= 0) at the current block height.
func (m *Meter) Add(amount int64) {
	if amount < 0 {
		panic("antibody: negative meter amount")
	}
	h := runtime.ChainHeight()
	m.prune(h)
	if n := len(m.buckets); n > 0 && m.buckets[n-1].height == h {
		m.buckets[n-1].sum = satAdd(m.buckets[n-1].sum, amount)
		return
	}
	m.buckets = append(m.buckets, bucket{height: h, sum: amount})
}

// Used returns the sum inside the current window.
func (m *Meter) Used() int64 {
	used, _ := m.usage()
	return used
}

// ID returns the meter id.
func (m *Meter) ID() string { return m.id }

// Limit returns the window limit.
func (m *Meter) Limit() int64 { return m.limit }

// WindowBlocks returns the window length in blocks.
func (m *Meter) WindowBlocks() int64 { return m.window }

func (m *Meter) usage() (used int64, over bool) {
	from := runtime.ChainHeight() - m.window
	for _, b := range m.buckets {
		if b.height > from {
			used = satAdd(used, b.sum)
		}
	}
	return used, used > m.limit
}

// prune drops buckets that left the window. Buckets are at distinct heights
// inside a window of at most MaxWindowBlocks, so the slice stays bounded.
func (m *Meter) prune(h int64) {
	from := h - m.window
	i := 0
	for i < len(m.buckets) && m.buckets[i].height <= from {
		i++
	}
	if i > 0 {
		m.buckets = append([]bucket(nil), m.buckets[i:]...)
	}
}

// SetMeterEnabled disables or re-enables a meter at runtime (FR-G-24).
// Owner only.
func (s *Shield) SetMeterEnabled(_ int, rlm realm, id string, enabled bool) {
	s.mustOwner(0, rlm)
	m := s.findMeter(id)
	if m == nil {
		panic("antibody: unknown meter " + id)
	}
	m.enabled = enabled
}

func (s *Shield) findMeter(id string) *Meter {
	for _, m := range s.meters {
		if m.id == id {
			return m
		}
	}
	return nil
}

// satAdd adds non-negative values, saturating instead of overflowing, so an
// attacker cannot wrap a meter back under its limit.
func satAdd(a, b int64) int64 {
	const max = int64(^uint64(0) >> 1)
	if b > max-a {
		return max
	}
	return a + b
}
