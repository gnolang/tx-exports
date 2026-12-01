package gembok

// Counter is an int that only its owner realm can change.
type Counter struct {
	lock Lock
	n    int
}

// NewCounter returns a zero Counter owned by the realm whose live cur is rlm.
// Typical use, in the owner realm: `var hits = gembok.NewCounter(0, cur)`
// inside `func init(cur realm)`.
func NewCounter(_ int, rlm realm) *Counter {
	return &Counter{lock: NewLock(0, rlm)}
}

// Inc adds 1. rlm must be the owner realm's live cur.
func (c *Counter) Inc(_ int, rlm realm) {
	c.lock.check("Counter.Inc", rlm)
	c.n++
}

// Add adds delta (may be negative). rlm must be the owner realm's live cur.
func (c *Counter) Add(_ int, rlm realm, delta int) {
	c.lock.check("Counter.Add", rlm)
	c.n += delta
}

// Get returns the current value. Anyone may read.
func (c *Counter) Get() int { return c.n }

// Owner returns the owner realm's package path.
func (c *Counter) Owner() string { return c.lock.Owner() }
