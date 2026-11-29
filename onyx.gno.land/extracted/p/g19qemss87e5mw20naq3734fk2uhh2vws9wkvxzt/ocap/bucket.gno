package ocap

const maxInt64 int64 = 9223372036854775807

// TokenBucket implements a deterministic, overflow-safe integer token-bucket
// rate limiter using explicit 64-bit integer arithmetic (zero floats).
type TokenBucket struct {
	Capacity       int64
	RefillPerSec   int64
	Tokens         int64
	LastRefillUnix int64
}

// NewTokenBucket initializes a full token bucket at nowUnix.
func NewTokenBucket(capacity, refillPerSec, nowUnix int64) TokenBucket {
	if capacity < 0 {
		capacity = 0
	}
	if refillPerSec < 0 {
		refillPerSec = 0
	}
	return TokenBucket{
		Capacity:       capacity,
		RefillPerSec:   refillPerSec,
		Tokens:         capacity,
		LastRefillUnix: nowUnix,
	}
}

// Remaining computes the current available tokens at nowUnix without mutating
// the bucket. Safe against backwards clock skew and int64 overflow.
func (b TokenBucket) Remaining(nowUnix int64) int64 {
	if b.Capacity <= 0 {
		return 0
	}
	tokens := b.Tokens
	if tokens < 0 {
		tokens = 0
	}
	if tokens >= b.Capacity {
		return b.Capacity
	}
	if b.RefillPerSec <= 0 || nowUnix <= b.LastRefillUnix {
		return tokens
	}

	elapsed := nowUnix - b.LastRefillUnix
	headroom := b.Capacity - tokens
	// Overflow-safe ceiling division: never adds headroom + RefillPerSec.
	neededSec := headroom / b.RefillPerSec
	if headroom%b.RefillPerSec > 0 {
		neededSec++
	}
	if elapsed >= neededSec {
		return b.Capacity
	}
	added := elapsed * b.RefillPerSec
	if added >= headroom {
		return b.Capacity
	}
	return tokens + added
}

// Refill updates Tokens and LastRefillUnix monotonically to nowUnix.
// If nowUnix <= LastRefillUnix, the bucket is left untouched (time-rewind defense).
func (b *TokenBucket) Refill(nowUnix int64) {
	if nowUnix <= b.LastRefillUnix {
		return
	}
	b.Tokens = b.Remaining(nowUnix)
	b.LastRefillUnix = nowUnix
}

// CanConsume performs a read-only check of whether amount can be drawn at nowUnix.
// Returns (true, 0) if sufficient tokens are available, or (false, deficit) otherwise.
func (b TokenBucket) CanConsume(amount, nowUnix int64) (bool, int64) {
	if amount <= 0 {
		return false, 0
	}
	avail := b.Remaining(nowUnix)
	if avail < amount {
		return false, amount - avail
	}
	return true, 0
}

// TryConsume refills the bucket to nowUnix and atomically consumes amount if
// sufficient tokens are available. On failure, Tokens is NOT decremented and
// (false, deficit) is returned.
func (b *TokenBucket) TryConsume(amount, nowUnix int64) (bool, int64) {
	if amount <= 0 {
		return false, 0
	}
	b.Refill(nowUnix)
	if b.Tokens < amount {
		return false, amount - b.Tokens
	}
	b.Tokens -= amount
	return true, 0
}

// UtilizationBps returns the consumed fraction of the bucket in basis points
// [0..10000] at nowUnix using overflow-safe integer math.
func (b TokenBucket) UtilizationBps(nowUnix int64) int64 {
	if b.Capacity <= 0 {
		return 10000
	}
	rem := b.Remaining(nowUnix)
	used := b.Capacity - rem
	if used <= 0 {
		return 0
	}
	if used >= b.Capacity {
		return 10000
	}
	if used <= maxInt64/10000 {
		return (used * 10000) / b.Capacity
	}
	// Fallback when used > maxInt64/10000: scale denominator down first.
	return used / (b.Capacity / 10000)
}

// SecondsUntilAvailable returns the number of seconds required until amount
// becomes available, 0 if immediately available, or -1 if impossible
// (amount > Capacity or RefillPerSec == 0).
func (b TokenBucket) SecondsUntilAvailable(amount, nowUnix int64) int64 {
	if amount <= 0 {
		return 0
	}
	if amount > b.Capacity {
		return -1
	}
	avail := b.Remaining(nowUnix)
	if avail >= amount {
		return 0
	}
	if b.RefillPerSec <= 0 {
		return -1
	}
	deficit := amount - avail
	// Ceiling division without overflow.
	rem := deficit % b.RefillPerSec
	q := deficit / b.RefillPerSec
	if rem > 0 {
		return q + 1
	}
	return q
}
