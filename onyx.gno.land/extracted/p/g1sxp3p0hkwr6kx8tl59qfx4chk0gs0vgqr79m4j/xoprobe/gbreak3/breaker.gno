package gbreak3

// Breaker (guard v2). A Breaker pauses a protocol when, inside a
// sliding window, either the total outflow or the price move exceeds a set
// rate. Once tripped it refuses every outflow until Resume. Who may call
// Resume (owner, council, timelock) is the realm's decision: this package
// only holds the state and the rule.
//
// The window is a ring of Window/Step buckets keyed by slot = t/Step. A
// check at time t counts the buckets with slot in (t/Step - n, t/Step], so
// an amount stops counting between Window-Step and Window seconds after it
// left. Gas is bounded by n, which NewBreaker caps at MaxBreakerSlots.

const (
	MaxBreakerSlots = 256
	// MaxBucketOut: a bucket's outflow saturates here, so a window sum
	// (at most 256 buckets) stays far inside int64 whatever is recorded.
	MaxBucketOut  = int64(1) << 53
	MaxPrice      = int64(1) << 42 // so (hi-lo)*10000 and MaxBreakerBps*lo fit in int64
	MaxBreakerBps = 100_000        // 1000%
)

const (
	BreakerPaused  = "breaker: paused"
	BreakerOutflow = "breaker: outflow over the window limit"
	BreakerPrice   = "breaker: price move over the window limit"
)

// BreakerBucket is one Step of the ring.
type BreakerBucket struct {
	Slot int64 // t/Step this bucket holds
	Out  int64 // outflow recorded in this slot
	Lo   int64 // lowest price seen in this slot, 0 = none
	Hi   int64 // highest price seen in this slot
}

// Breaker is one protocol's breaker state. Fields are exported so the realm
// can render them; change them only through the methods.
type Breaker struct {
	Window     int64 // seconds
	Step       int64 // bucket width in seconds; Window % Step == 0
	MaxOut     int64 // max outflow in a window; 0 = no outflow rule
	MaxMoveBps int64 // max (hi-lo)/lo in basis points in a window; 0 = no price rule
	Paused     bool
	Reason     string // why it tripped
	TrippedAt  int64
	LastT      int64
	Ring       []BreakerBucket
}

// NewBreaker panics on parameters that cannot work.
func NewBreaker(window, step, maxOut, maxMoveBps int64) *Breaker {
	if step <= 0 || window < step || window%step != 0 || window/step > MaxBreakerSlots {
		panic("breaker: bad window")
	}
	if maxOut < 0 || maxOut > MaxBucketOut || maxMoveBps < 0 || maxMoveBps > MaxBreakerBps {
		panic("breaker: bad limit")
	}
	return &Breaker{Window: window, Step: step, MaxOut: maxOut, MaxMoveBps: maxMoveBps,
		Ring: make([]BreakerBucket, window/step)}
}

// clock checks that time does not go back and records t.
func (b *Breaker) clock(t int64) {
	if t < b.LastT {
		panic("breaker: time went back")
	}
	b.LastT = t
}

func checkAmount(amount int64) {
	if amount <= 0 {
		panic("breaker: amount must be positive")
	}
	if amount > MaxAmount {
		panic("breaker: amount too large")
	}
}

// addOut adds amount to a bucket, saturating at MaxBucketOut.
func addOut(k *BreakerBucket, amount int64) {
	if amount > MaxBucketOut-k.Out {
		k.Out = MaxBucketOut
		return
	}
	k.Out += amount
}

// bucket returns the bucket for time t, clearing it if it held an older slot.
func (b *Breaker) bucket(t int64) *BreakerBucket {
	b.clock(t)
	slot := t / b.Step
	k := &b.Ring[slot%int64(len(b.Ring))]
	if k.Slot != slot {
		*k = BreakerBucket{Slot: slot}
	}
	return k
}

// live reports whether bucket k still counts at slot nowSlot.
func (b *Breaker) live(k BreakerBucket, nowSlot int64) bool {
	return k.Slot > nowSlot-int64(len(b.Ring)) && k.Slot <= nowSlot
}

// WindowOut is the outflow counted at time t.
func (b *Breaker) WindowOut(t int64) int64 {
	nowSlot, sum := t/b.Step, int64(0)
	for _, k := range b.Ring {
		if b.live(k, nowSlot) {
			sum += k.Out
		}
	}
	return sum
}

func (b *Breaker) trip(reason string, t int64) string {
	b.clock(t)
	b.Paused, b.Reason, b.TrippedAt = true, reason, t
	return reason
}

// Out asks to send amount at time t. It returns "" and records the amount,
// or returns the refusal. An amount that would take the window over MaxOut
// trips the breaker and is not recorded. The caller must not panic after a
// refusal, or the trip is reverted with it.
func (b *Breaker) Out(amount, t int64) string {
	checkAmount(amount)
	b.clock(t)
	if b.Paused {
		return BreakerPaused
	}
	k := b.bucket(t)
	if b.MaxOut > 0 && amount > b.MaxOut-b.WindowOut(t) {
		return b.trip(BreakerOutflow, t)
	}
	addOut(k, amount)
	return ""
}

// Price records an observed price at time t and trips the breaker when the
// spread of prices seen in the window exceeds MaxMoveBps of the low.
func (b *Breaker) Price(p, t int64) string {
	if p <= 0 || p > MaxPrice {
		panic("breaker: bad price")
	}
	k := b.bucket(t)
	if k.Lo == 0 || p < k.Lo {
		k.Lo = p
	}
	if p > k.Hi {
		k.Hi = p
	}
	if b.Paused || b.MaxMoveBps == 0 {
		return ""
	}
	nowSlot, lo, hi := t/b.Step, p, p
	for _, x := range b.Ring {
		if b.live(x, nowSlot) && x.Lo != 0 {
			if x.Lo < lo {
				lo = x.Lo
			}
			if x.Hi > hi {
				hi = x.Hi
			}
		}
	}
	if (hi-lo)*10000 > b.MaxMoveBps*lo {
		return b.trip(BreakerPrice, t)
	}
	return ""
}

// Trip pauses by hand (an owner, council or model decision).
func (b *Breaker) Trip(reason string, t int64) {
	if reason == "" {
		panic("breaker: empty reason")
	}
	b.trip(reason, t) // checks the clock
}

// Resume lifts the pause. Recorded outflow keeps counting; the price window
// restarts, because resuming accepts the new price level.
func (b *Breaker) Resume(t int64) {
	if !b.Paused {
		panic("breaker: not paused")
	}
	b.bucket(t) // checks the clock before anything changes
	b.Paused, b.Reason = false, ""
	for i := range b.Ring {
		b.Ring[i].Lo, b.Ring[i].Hi = 0, 0
	}
}
