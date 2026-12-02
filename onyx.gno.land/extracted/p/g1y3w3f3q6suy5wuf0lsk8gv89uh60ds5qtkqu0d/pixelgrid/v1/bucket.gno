package pixelgrid

import "time"

// BucketConfig describes a token bucket: up to Capacity tokens, refilled at
// one token per Refill interval.
type BucketConfig struct {
	Capacity int
	Refill   time.Duration
}

// Bucket is a deterministic token bucket driven by caller-supplied time
// (normally block time via time.Now()). It is safe to persist in a realm.
//
// Times are stored as Unix nanoseconds rather than time.Time: a persisted
// time.Time drags its *Location along, which costs far more storage.
type Bucket struct {
	tokens  int
	updated int64 // Unix nanos at which `tokens` was last exactly accurate
}

// NewBucket returns a full bucket.
func NewBucket(cfg BucketConfig, now time.Time) *Bucket {
	cfg.validate()
	return &Bucket{tokens: cfg.Capacity, updated: now.UnixNano()}
}

func (cfg BucketConfig) validate() {
	if cfg.Capacity <= 0 || cfg.Refill <= 0 {
		panic("pixelgrid: invalid bucket config")
	}
}

// settle returns the token count at `now` and the matching reference time,
// without mutating the bucket. Partial refill progress is preserved.
func (b *Bucket) settle(cfg BucketConfig, now time.Time) (int, int64) {
	n := now.UnixNano()
	if b.tokens >= cfg.Capacity {
		return cfg.Capacity, n
	}
	if n <= b.updated {
		return b.tokens, b.updated
	}
	gained := int((n - b.updated) / int64(cfg.Refill))
	tokens := b.tokens + gained
	if tokens >= cfg.Capacity {
		return cfg.Capacity, n
	}
	return tokens, b.updated + int64(gained)*int64(cfg.Refill)
}

// Available returns how many tokens can be spent at `now`.
func (b *Bucket) Available(cfg BucketConfig, now time.Time) int {
	n, _ := b.settle(cfg, now)
	return n
}

// NextIn returns how long until the next token is minted (0 if full).
func (b *Bucket) NextIn(cfg BucketConfig, now time.Time) time.Duration {
	n, ref := b.settle(cfg, now)
	if n >= cfg.Capacity {
		return 0
	}
	return time.Duration(ref + int64(cfg.Refill) - now.UnixNano())
}

// Take spends n tokens at `now`. It returns false (and spends nothing) if
// fewer than n tokens are available.
func (b *Bucket) Take(cfg BucketConfig, now time.Time, n int) bool {
	cfg.validate()
	if n <= 0 {
		panic("pixelgrid: must take a positive number of tokens")
	}
	tokens, ref := b.settle(cfg, now)
	if tokens < n {
		return false
	}
	b.tokens = tokens - n
	b.updated = ref
	return true
}
