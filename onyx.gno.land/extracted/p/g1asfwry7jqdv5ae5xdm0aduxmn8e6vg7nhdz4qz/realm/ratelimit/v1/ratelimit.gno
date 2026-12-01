// Package ratelimit limits paid or privileged operations with a token bucket.
package ratelimit

type Bucket struct {
	capacity int64
	refill   int64
	interval int64
	balance  int64
	updated  int64
}

// New starts a full bucket. Refills occur at whole intervals from now.
func New(capacity, refill, interval, now int64) (Bucket, bool) {
	if capacity <= 0 || refill <= 0 || interval <= 0 || now < 0 {
		return Bucket{}, false
	}
	return Bucket{capacity, refill, interval, capacity, now}, true
}

func (b Bucket) refreshed(now int64) Bucket {
	steps := (now - b.updated) / b.interval
	b.updated += steps * b.interval
	missing := b.capacity - b.balance
	if missing == 0 || steps >= (missing-1)/b.refill+1 {
		b.balance = b.capacity
	} else {
		b.balance += steps * b.refill
	}
	return b
}

func (b Bucket) Available(now int64) int64 {
	if b.interval == 0 || now < b.updated {
		return 0
	}
	return b.refreshed(now).balance
}

// Consume returns the bucket with the cost deducted from its refilled balance.
func (b Bucket) Consume(cost, now int64) (Bucket, bool) {
	if cost <= 0 || b.interval == 0 || now < b.updated {
		return b, false
	}
	next := b.refreshed(now)
	if cost > next.balance {
		return b, false
	}
	next.balance -= cost
	return next, true
}
