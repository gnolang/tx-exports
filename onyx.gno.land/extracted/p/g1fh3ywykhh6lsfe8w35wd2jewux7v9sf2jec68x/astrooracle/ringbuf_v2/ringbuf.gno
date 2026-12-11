package ringbuf_v2

import (
	"errors"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
)

var (
	ErrNoData          = errors.New("astrooracle/ringbuf_v2: no price data")
	ErrInvalidWindow   = errors.New("astrooracle/ringbuf_v2: twap window must be positive")
	ErrNoWindowSamples = errors.New("astrooracle/ringbuf_v2: insufficient time span in twap window")
)

// RingBuffer stores a fixed-capacity history of PriceData to keep storage deposits bounded.
type RingBuffer struct {
	items []types_v2.PriceData
	head  int
	count int
	cap   int
}

// New preallocates a fixed-capacity RingBuffer (defaults to 32 if capacity <= 0).
func New(capacity int) *RingBuffer {
	if capacity <= 0 {
		capacity = 32
	}
	return &RingBuffer{
		items: make([]types_v2.PriceData, capacity),
		head:  0,
		count: 0,
		cap:   capacity,
	}
}

// Capacity returns the fixed slot capacity of the buffer.
func (r *RingBuffer) Capacity() int {
	return r.cap
}

// Count returns the number of populated entries (up to Capacity).
func (r *RingBuffer) Count() int {
	return r.count
}

// Push writes a new PriceData entry, overwriting the oldest entry once full.
func (r *RingBuffer) Push(p types_v2.PriceData) {
	r.items[r.head] = p
	r.head = (r.head + 1) % r.cap
	if r.count < r.cap {
		r.count++
	}
}

// Latest returns the most recently pushed PriceData entry.
func (r *RingBuffer) Latest() (types_v2.PriceData, bool) {
	if r.count == 0 {
		return types_v2.PriceData{}, false
	}
	idx := (r.head - 1 + r.cap) % r.cap
	return r.items[idx], true
}

// GetByRound searches stored history for a specific roundID.
func (r *RingBuffer) GetByRound(roundID uint64) (types_v2.PriceData, bool) {
	for i := 0; i < r.count; i++ {
		idx := (r.head - 1 - i + r.cap) % r.cap
		if r.items[idx].RoundID == roundID {
			return r.items[idx], true
		}
	}
	return types_v2.PriceData{}, false
}

// Recent returns up to limit entries ordered newest-first.
func (r *RingBuffer) Recent(limit int) []types_v2.PriceData {
	if r.count == 0 || limit <= 0 {
		return nil
	}
	if limit > r.count {
		limit = r.count
	}
	out := make([]types_v2.PriceData, limit)
	for i := 0; i < limit; i++ {
		idx := (r.head - 1 - i + r.cap) % r.cap
		out[i] = r.items[idx]
	}
	return out
}

// ComputeTWAP computes the time-weighted average price over [now - windowSec, now].
func (r *RingBuffer) ComputeTWAP(windowSec int64, now int64) (uint64, error) {
	avg, _, err := r.ComputeTWAPWithCount(windowSec, now)
	return avg, err
}

// ComputeTWAPWithCount computes TWAP over [now - windowSec, now] and returns the number of contributing segments.
func (r *RingBuffer) ComputeTWAPWithCount(windowSec int64, now int64) (uint64, int, error) {
	if r.count == 0 {
		return 0, 0, ErrNoData
	}
	if windowSec <= 0 {
		return 0, 0, ErrInvalidWindow
	}

	windowStart := now - windowSec
	oldestIdx := (r.head - r.count + r.cap) % r.cap

	var totalWeighted types_v2.U128
	var totalDuration int64
	samples := 0

	for i := 0; i < r.count; i++ {
		curIdx := (oldestIdx + i) % r.cap
		cur := r.items[curIdx]

		segStart := cur.Timestamp
		var segEnd int64
		if i+1 < r.count {
			nextIdx := (oldestIdx + i + 1) % r.cap
			segEnd = r.items[nextIdx].Timestamp
		} else {
			segEnd = now
		}

		if segEnd <= windowStart || segStart >= now {
			continue
		}
		if segStart < windowStart {
			segStart = windowStart
		}
		if segEnd > now {
			segEnd = now
		}
		dt := segEnd - segStart
		if dt <= 0 {
			continue
		}

		term := types_v2.Mul64(cur.Price, uint64(dt))
		var ov bool
		totalWeighted, ov = totalWeighted.Add(term)
		if ov {
			return 0, 0, ErrNoWindowSamples
		}
		totalDuration += dt
		samples++
	}

	if totalDuration <= 0 || samples == 0 {
		return 0, 0, ErrNoWindowSamples
	}

	avg, _ := totalWeighted.Div64(uint64(totalDuration))
	if avg.Hi != 0 {
		return 0, 0, ErrNoWindowSamples
	}
	return avg.Lo, samples, nil
}
