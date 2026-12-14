// SPDX-License-Identifier: GPL-3.0-or-later

package policy

// usage is one fixed time bucket of spend and transaction count.
type usage struct {
	Bucket int64
	Spent  int64
	Count  int64
}

// Ledger is a caller-owned, fixed-bucket usage store.
// It is not a package global. Realms keep their own *Ledger in realm storage.
// Reads are safe on a nil Ledger and return zeros. Writes require a value
// from NewLedger. Each key keeps at most MaxBucketsPerKey buckets; older
// buckets are dropped when a new one is inserted.
type Ledger struct {
	series map[string][]usage
}

// NewLedger returns an empty ledger.
func NewLedger() *Ledger {
	return &Ledger{series: make(map[string][]usage)}
}

// Buckets reports how many buckets are stored for key.
func (l *Ledger) Buckets(key string) int {
	if l == nil {
		return 0
	}
	return len(l.series[key])
}

// SpentAt returns the spent total stored in one bucket.
func (l *Ledger) SpentAt(key string, bucket int64) int64 {
	if l == nil {
		return 0
	}
	for _, u := range l.series[key] {
		if u.Bucket == bucket {
			return u.Spent
		}
	}
	return 0
}

// CountAt returns the transaction count stored in one bucket.
func (l *Ledger) CountAt(key string, bucket int64) int64 {
	if l == nil {
		return 0
	}
	for _, u := range l.series[key] {
		if u.Bucket == bucket {
			return u.Count
		}
	}
	return 0
}

// Sum adds spent and count across buckets in [from, to] inclusive.
// A nil ledger returns zeros. The sum itself is overflow-checked.
func (l *Ledger) Sum(key string, from, to int64) (spent int64, count int64, err error) {
	if l == nil {
		return 0, 0, nil
	}
	if to < from {
		return 0, 0, nil
	}
	for _, u := range l.series[key] {
		if u.Bucket < from || u.Bucket > to {
			continue
		}
		spent, err = add64(spent, u.Spent)
		if err != nil {
			return 0, 0, err
		}
		count, err = add64(count, u.Count)
		if err != nil {
			return 0, 0, err
		}
	}
	return spent, count, nil
}

// Add applies spent and count to one bucket, then prunes oldest buckets
// down to MaxBucketsPerKey. spent and count must be >= 0. A zero add of
// both leaves the bucket unchanged and does not create one.
func (l *Ledger) Add(key string, bucket, spent, count int64) error {
	if l == nil {
		return ErrNilLedger
	}
	if key == "" {
		return ErrSpecField
	}
	if bucket < 0 || spent < 0 || count < 0 {
		return ErrNegative
	}
	if spent == 0 && count == 0 {
		return nil
	}
	xs := l.series[key]
	idx := -1
	for i := range xs {
		if xs[i].Bucket == bucket {
			idx = i
			break
		}
	}
	if idx >= 0 {
		nextSpent, err := add64(xs[idx].Spent, spent)
		if err != nil {
			return err
		}
		nextCount, err := add64(xs[idx].Count, count)
		if err != nil {
			return err
		}
		xs[idx].Spent = nextSpent
		xs[idx].Count = nextCount
	} else {
		xs = insertBucket(xs, usage{Bucket: bucket, Spent: spent, Count: count})
	}
	if len(xs) > MaxBucketsPerKey {
		trimmed := make([]usage, MaxBucketsPerKey)
		copy(trimmed, xs[len(xs)-MaxBucketsPerKey:])
		xs = trimmed
	}
	l.series[key] = xs
	return nil
}

func insertBucket(xs []usage, u usage) []usage {
	i := 0
	for i < len(xs) && xs[i].Bucket < u.Bucket {
		i++
	}
	xs = append(xs, usage{})
	copy(xs[i+1:], xs[i:])
	xs[i] = u
	return xs
}
