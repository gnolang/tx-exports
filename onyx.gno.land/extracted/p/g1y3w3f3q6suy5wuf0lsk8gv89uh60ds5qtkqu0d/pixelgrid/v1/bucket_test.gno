package pixelgrid

import (
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
)

var (
	cfg = BucketConfig{Capacity: 5, Refill: 10 * time.Second}
	t0  = time.Unix(1700000000, 0)
)

func TestBucketStartsFull(t *testing.T) {
	b := NewBucket(cfg, t0)
	uassert.Equal(t, 5, b.Available(cfg, t0))
	uassert.Equal(t, int64(0), int64(b.NextIn(cfg, t0)))
}

func TestBucketTakeAndRefill(t *testing.T) {
	b := NewBucket(cfg, t0)
	uassert.True(t, b.Take(cfg, t0, 5))
	uassert.Equal(t, 0, b.Available(cfg, t0))
	uassert.False(t, b.Take(cfg, t0, 1), "empty bucket must refuse")
	uassert.Equal(t, int64(10*time.Second), int64(b.NextIn(cfg, t0)))

	// 25s later: 2 tokens minted, 5s of progress towards the 3rd.
	t1 := t0.Add(25 * time.Second)
	uassert.Equal(t, 2, b.Available(cfg, t1))
	uassert.Equal(t, int64(5*time.Second), int64(b.NextIn(cfg, t1)))

	// Spending keeps the partial progress: the 3rd token still lands at t0+30s.
	uassert.True(t, b.Take(cfg, t1, 1))
	uassert.Equal(t, 1, b.Available(cfg, t1))
	uassert.Equal(t, 2, b.Available(cfg, t0.Add(30*time.Second)))
}

func TestBucketCapsAtCapacity(t *testing.T) {
	b := NewBucket(cfg, t0)
	uassert.True(t, b.Take(cfg, t0, 3))
	later := t0.Add(24 * time.Hour)
	uassert.Equal(t, 5, b.Available(cfg, later))
	uassert.True(t, b.Take(cfg, later, 5))
	uassert.Equal(t, 0, b.Available(cfg, later))
}

func TestBucketFailedTakeSpendsNothing(t *testing.T) {
	b := NewBucket(cfg, t0)
	uassert.False(t, b.Take(cfg, t0, 6))
	uassert.Equal(t, 5, b.Available(cfg, t0))
}

func TestBucketInvalidUse(cur realm, t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "pixelgrid: invalid bucket config", func() {
		NewBucket(BucketConfig{Capacity: 0, Refill: time.Second}, t0)
	})
	b := NewBucket(cfg, t0)
	uassert.PanicsWithMessage(t, cur, "pixelgrid: must take a positive number of tokens", func() {
		b.Take(cfg, t0, 0)
	})
}
