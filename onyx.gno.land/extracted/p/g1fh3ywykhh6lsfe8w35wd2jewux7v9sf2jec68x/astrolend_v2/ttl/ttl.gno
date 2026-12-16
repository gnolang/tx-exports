// Package ttl provides a reusable Gno-native expiring state primitive (TTL Store)
// and cross-realm Prunable interface backed by dual AVL trees for O(K log N)
// chronological pruning and physical GnoVM storage deposit reclamation.
package ttl

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	MinTTLSec          int64  = 60
	DefaultMaxTTLSec   int64  = 365 * 86_400
	DefaultPruneBatch  int    = 25
	MaxPruneBatch      int    = 100
	EntryOverheadBytes uint64 = 192
)

// Prunable is implemented by any Gno realm whose expiring records can be
// swept permissionlessly by storage_pool_v1 keepers to unlock GNOT storage deposits.
type Prunable interface {
	PruneExpired(cur realm, maxItems int) (prunedCount uint64, freedBytes uint64)
	ExpiredCount(now int64) uint64
	StatsJSON(now int64) string
}

// Entry represents a single TTL-managed state record.
type Entry struct {
	Key       string
	Payload   string
	Owner     address
	CreatedAt int64
	ExpiresAt int64
	EstBytes  uint64
}

// Store maintains O(log N) lookup and O(K log N) chronological expiry pruning
// using paired AVL trees (entries + expiryIndex).
type Store struct {
	entries          avl.Tree // key -> *Entry
	expiryIndex      avl.Tree // padTs20(expiresAt) + ":" + key -> key
	defaultTTLSec    int64
	maxTTLSec        int64
	totalStoredBytes uint64
	totalPrunedCount uint64
	totalFreedBytes  uint64
}

// NewStore creates a TTL Store with bounded TTL bounds.
func NewStore(defaultTTLSec, maxTTLSec int64) *Store {
	if defaultTTLSec < MinTTLSec {
		defaultTTLSec = MinTTLSec
	}
	if maxTTLSec < defaultTTLSec {
		maxTTLSec = DefaultMaxTTLSec
	}
	return &Store{
		defaultTTLSec: defaultTTLSec,
		maxTTLSec:     maxTTLSec,
	}
}

func padTs20(ts int64) string {
	if ts < 0 {
		ts = 0
	}
	s := strconv.FormatInt(ts, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func expiryKey(expiresAt int64, key string) string {
	return padTs20(expiresAt) + ":" + key
}

func estimateBytes(key, payload string, owner address) uint64 {
	return uint64(len(key)*2) + uint64(len(payload)) + uint64(len(owner.String())) + EntryOverheadBytes
}

func (s *Store) clampTTL(ttlSec int64) int64 {
	if ttlSec <= 0 {
		ttlSec = s.defaultTTLSec
	}
	if ttlSec < MinTTLSec {
		panic("ttl: duration below 60s minimum")
	}
	if ttlSec > s.maxTTLSec {
		panic("ttl: duration exceeds store maximum")
	}
	return ttlSec
}

// Set inserts or updates a record with deterministic byte accounting and TTL indexing.
func (s *Store) Set(key, payload string, owner address, ttlSec int64, now int64) (estBytes uint64, expiresAt int64) {
	if key == "" {
		panic("ttl: empty key")
	}
	ttlSec = s.clampTTL(ttlSec)
	expiresAt = now + ttlSec
	estBytes = estimateBytes(key, payload, owner)

	if prev := s.entries.Get(key); prev != nil {
		old := prev.(*Entry)
		s.expiryIndex.Remove(expiryKey(old.ExpiresAt, key))
		if s.totalStoredBytes >= old.EstBytes {
			s.totalStoredBytes -= old.EstBytes
		} else {
			s.totalStoredBytes = 0
		}
	}

	e := &Entry{
		Key:       key,
		Payload:   payload,
		Owner:     owner,
		CreatedAt: now,
		ExpiresAt: expiresAt,
		EstBytes:  estBytes,
	}
	s.entries.Set(key, e)
	s.expiryIndex.Set(expiryKey(expiresAt, key), key)
	s.totalStoredBytes += estBytes
	return estBytes, expiresAt
}

// Get returns a live record, enforcing lazy expiry at `now >= ExpiresAt`.
func (s *Store) Get(key string, now int64) (Entry, bool) {
	v := s.entries.Get(key)
	if v == nil {
		return Entry{}, false
	}
	e := v.(*Entry)
	if now >= e.ExpiresAt {
		return Entry{}, false
	}
	return *e, true
}

// Delete removes a record physically from both AVL trees.
func (s *Store) Delete(key string) (freedBytes uint64, ok bool) {
	v := s.entries.Get(key)
	if v == nil {
		return 0, false
	}
	e := v.(*Entry)
	s.entries.Remove(key)
	s.expiryIndex.Remove(expiryKey(e.ExpiresAt, key))
	freedBytes = e.EstBytes
	if s.totalStoredBytes >= freedBytes {
		s.totalStoredBytes -= freedBytes
	} else {
		s.totalStoredBytes = 0
	}
	s.totalPrunedCount++
	s.totalFreedBytes += freedBytes
	return freedBytes, true
}

// Touch extends a live entry's expiration timestamp and re-indexes it in expiryIndex.
func (s *Store) Touch(key string, extraTTLSec int64, now int64) (newExpiresAt int64, ok bool) {
	v := s.entries.Get(key)
	if v == nil {
		return 0, false
	}
	e := v.(*Entry)
	if now >= e.ExpiresAt {
		return 0, false
	}
	extraTTLSec = s.clampTTL(extraTTLSec)
	newExpiresAt = now + extraTTLSec
	if newExpiresAt < e.ExpiresAt {
		newExpiresAt = e.ExpiresAt
	}
	s.expiryIndex.Remove(expiryKey(e.ExpiresAt, key))
	e.ExpiresAt = newExpiresAt
	s.expiryIndex.Set(expiryKey(newExpiresAt, key), key)
	return newExpiresAt, true
}

// Prune physically deletes up to `maxItems` expired records in chronological order,
// reclaiming GnoVM storage bytes without mutating the AVL tree mid-iteration.
func (s *Store) Prune(maxItems int, now int64) (prunedCount uint64, freedBytes uint64) {
	if maxItems <= 0 {
		maxItems = DefaultPruneBatch
	}
	if maxItems > MaxPruneBatch {
		maxItems = MaxPruneBatch
	}

	limitKey := expiryKey(now, "~")
	var toDelete []string
	var idxToDelete []string

	s.expiryIndex.Iterate("", limitKey, func(idxKey string, val any) bool {
		if len(toDelete) >= maxItems {
			return true
		}
		k := val.(string)
		v := s.entries.Get(k)
		if v == nil {
			idxToDelete = append(idxToDelete, idxKey)
			return false
		}
		e := v.(*Entry)
		if now < e.ExpiresAt {
			return true
		}
		toDelete = append(toDelete, k)
		idxToDelete = append(idxToDelete, idxKey)
		return len(toDelete) >= maxItems
	})

	for _, idxKey := range idxToDelete {
		s.expiryIndex.Remove(idxKey)
	}
	for _, k := range toDelete {
		v := s.entries.Get(k)
		if v == nil {
			continue
		}
		e := v.(*Entry)
		s.entries.Remove(k)
		prunedCount++
		freedBytes += e.EstBytes
	}

	if s.totalStoredBytes >= freedBytes {
		s.totalStoredBytes -= freedBytes
	} else {
		s.totalStoredBytes = 0
	}
	s.totalPrunedCount += prunedCount
	s.totalFreedBytes += freedBytes
	return prunedCount, freedBytes
}

// ExpiredCount returns the number of entries currently expired at `now`.
func (s *Store) ExpiredCount(now int64) uint64 {
	var count uint64
	limitKey := expiryKey(now, "~")
	s.expiryIndex.Iterate("", limitKey, func(_ string, val any) bool {
		k := val.(string)
		v := s.entries.Get(k)
		if v == nil {
			return false
		}
		if now < v.(*Entry).ExpiresAt {
			return true
		}
		count++
		return false
	})
	return count
}

func (s *Store) ActiveCount(now int64) uint64 {
	tot := uint64(s.entries.Size())
	exp := s.ExpiredCount(now)
	if exp >= tot {
		return 0
	}
	return tot - exp
}

func (s *Store) TotalEntries() int         { return s.entries.Size() }
func (s *Store) TotalStoredBytes() uint64  { return s.totalStoredBytes }
func (s *Store) TotalPrunedCount() uint64  { return s.totalPrunedCount }
func (s *Store) TotalFreedBytes() uint64   { return s.totalFreedBytes }

// ListEntries returns entries in bounded descending order (most recent keys first).
func (s *Store) ListEntries(offset, limit int) []Entry {
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	if offset < 0 {
		offset = 0
	}
	total := s.entries.Size()
	if offset >= total {
		return nil
	}
	out := make([]Entry, 0, limit)
	s.entries.ReverseIterateByOffset(offset, limit, func(_ string, val any) bool {
		if val != nil {
			e := val.(*Entry)
			out = append(out, *e)
		}
		return false
	})
	return out
}

// StatsJSON exports machine-readable storage & pruning telemetry.
func (s *Store) StatsJSON(now int64) string {
	exp := s.ExpiredCount(now)
	tot := uint64(s.entries.Size())
	act := uint64(0)
	if tot > exp {
		act = tot - exp
	}
	return `{"total_entries":` + strconv.FormatUint(tot, 10) +
		`,"active_entries":` + strconv.FormatUint(act, 10) +
		`,"expired_entries":` + strconv.FormatUint(exp, 10) +
		`,"stored_bytes":` + strconv.FormatUint(s.totalStoredBytes, 10) +
		`,"total_pruned":` + strconv.FormatUint(s.totalPrunedCount, 10) +
		`,"total_freed_bytes":` + strconv.FormatUint(s.totalFreedBytes, 10) + `}`
}
