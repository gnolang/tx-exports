// Package leaderboard provides a bounded, deterministic Top-K ranking structure
// with O(K) incremental upserts to avoid O(N log N) full scans on Gno realms.
package leaderboard_v5

const DefaultCapacity = 64

type Entry struct {
	Key       string
	Score     int64
	Secondary int64
}

// Compare returns true if a strictly ranks ahead of b:
// Score descending, then Secondary descending, then Key ascending.
func Compare(a, b Entry) bool {
	if a.Score != b.Score {
		return a.Score > b.Score
	}
	if a.Secondary != b.Secondary {
		return a.Secondary > b.Secondary
	}
	return a.Key < b.Key
}

type Board struct {
	capacity int
	items    []Entry
}

// New creates a bounded Top-K leaderboard. Non-positive capacity defaults to DefaultCapacity.
func New(capacity int) *Board {
	if capacity <= 0 {
		capacity = DefaultCapacity
	}
	return &Board{
		capacity: capacity,
		items:    make([]Entry, 0, capacity),
	}
}

func (b *Board) Cap() int {
	return b.capacity
}

func (b *Board) Len() int {
	return len(b.items)
}

func (b *Board) Reset() {
	b.items = b.items[:0]
}

// Upsert inserts or updates an entry and keeps the bounded board sorted in O(K).
func (b *Board) Upsert(e Entry) {
	if e.Key == "" {
		return
	}

	idx := -1
	for i := range b.items {
		if b.items[i].Key == e.Key {
			idx = i
			break
		}
	}

	if idx >= 0 {
		b.items[idx] = e
		// Bubble up if rank improved
		for idx > 0 && Compare(b.items[idx], b.items[idx-1]) {
			b.items[idx], b.items[idx-1] = b.items[idx-1], b.items[idx]
			idx--
		}
		// Bubble down if rank dropped
		for idx+1 < len(b.items) && Compare(b.items[idx+1], b.items[idx]) {
			b.items[idx], b.items[idx+1] = b.items[idx+1], b.items[idx]
			idx++
		}
		return
	}

	// Fast reject when board is full and new entry does not beat lowest cached entry
	if len(b.items) >= b.capacity && !Compare(e, b.items[len(b.items)-1]) {
		return
	}

	pos := len(b.items)
	for i := range b.items {
		if Compare(e, b.items[i]) {
			pos = i
			break
		}
	}

	if len(b.items) < b.capacity {
		b.items = append(b.items, Entry{})
		for j := len(b.items) - 1; j > pos; j-- {
			b.items[j] = b.items[j-1]
		}
		b.items[pos] = e
		return
	}

	// Shift down and evict last slot
	for j := len(b.items) - 1; j > pos; j-- {
		b.items[j] = b.items[j-1]
	}
	b.items[pos] = e
}

// Remove deletes an entry by key and returns true if present.
func (b *Board) Remove(key string) bool {
	for i := range b.items {
		if b.items[i].Key == key {
			b.items = append(b.items[:i], b.items[i+1:]...)
			return true
		}
	}
	return false
}

// Top returns a defensive copy of up to limit entries (all cached if limit <= 0).
func (b *Board) Top(limit int) []Entry {
	n := len(b.items)
	if limit > 0 && limit < n {
		n = limit
	}
	out := make([]Entry, n)
	copy(out, b.items[:n])
	return out
}

// RankOf returns the 1-based rank of key, or 0 if not in the cached Top-K.
func (b *Board) RankOf(key string) int {
	for i := range b.items {
		if b.items[i].Key == key {
			return i + 1
		}
	}
	return 0
}

// MinThreshold returns the lowest-ranked entry in the board when non-empty.
func (b *Board) MinThreshold() (Entry, bool) {
	if len(b.items) == 0 {
		return Entry{}, false
	}
	return b.items[len(b.items)-1], true
}
