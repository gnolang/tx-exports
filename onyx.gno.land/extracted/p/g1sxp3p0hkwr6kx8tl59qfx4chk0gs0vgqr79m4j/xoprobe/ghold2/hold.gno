package ghold2

// Hold queue (guard v2). Generalises the vault's single pending slot: a
// REVIEW verdict parks the payment here until an approver takes it, someone
// cancels it, or it expires. A hold is live while t - Created < TTL, so it
// expires exactly TTL seconds after it was added. IDs start at 1, only grow,
// and are never reused. Who may approve or cancel is the realm's decision.
//
// Held amounts are still the protocol's money: a realm that pays from a
// balance should count LiveSum against it, or approving a hold may overdraw.

const (
	MaxHolds = 64
	MaxTTL   = int64(100 * 365 * 86400) // seconds
)

// Hold is one parked payment. Ref is the caller's own reference (for example
// a receipt number), carried untouched.
type Hold struct {
	ID      int64
	To      string
	Amount  int64
	Created int64
	Ref     int64
}

// HoldQueue holds at most Cap payments, oldest first.
type HoldQueue struct {
	TTL    int64
	Cap    int
	NextID int64
	Items  []Hold
}

func NewHoldQueue(ttl int64, capacity int) *HoldQueue {
	if ttl <= 0 || ttl > MaxTTL {
		panic("hold: bad ttl")
	}
	if capacity <= 0 || capacity > MaxHolds {
		panic("hold: bad cap")
	}
	return &HoldQueue{TTL: ttl, Cap: capacity, NextID: 1}
}

// Live reports whether h is still held at t.
func (q *HoldQueue) Live(h Hold, t int64) bool { return t-h.Created < q.TTL }

// Sweep removes the holds that expired by t and returns them, oldest first,
// so the realm can mark their receipts.
func (q *HoldQueue) Sweep(t int64) []Hold {
	var gone []Hold
	keep := q.Items[:0]
	for _, h := range q.Items {
		if q.Live(h, t) {
			keep = append(keep, h)
		} else {
			gone = append(gone, h)
		}
	}
	q.Items = keep
	return gone
}

// Full reports whether Add at t would find no room after sweeping.
func (q *HoldQueue) Full(t int64) bool {
	n := 0
	for _, h := range q.Items {
		if q.Live(h, t) {
			n++
		}
	}
	return n >= q.Cap
}

// Add sweeps, then parks a payment. It returns the new ID and what the sweep
// removed. It panics when the queue is still full: check Full first and
// refuse the payment instead.
func (q *HoldQueue) Add(to string, amount, ref, t int64) (int64, []Hold) {
	if amount <= 0 || amount > MaxAmount {
		panic("hold: amount must be positive")
	}
	if t < 0 {
		panic("hold: bad time")
	}
	if n := len(q.Items); n > 0 && t < q.Items[n-1].Created {
		panic("hold: time went back") // keeps Items oldest first
	}
	gone := q.Sweep(t)
	if len(q.Items) >= q.Cap {
		panic("hold: queue full")
	}
	id := q.NextID
	q.NextID++
	q.Items = append(q.Items, Hold{ID: id, To: to, Amount: amount, Created: t, Ref: ref})
	return id, gone
}

func (q *HoldQueue) find(id int64) int {
	for i, h := range q.Items {
		if h.ID == id {
			return i
		}
	}
	panic("hold: not found")
}

func (q *HoldQueue) remove(i int) Hold {
	h := q.Items[i]
	q.Items = append(q.Items[:i], q.Items[i+1:]...)
	return h
}

// Get returns the hold with this ID, live or expired but not yet swept.
func (q *HoldQueue) Get(id int64) (Hold, bool) {
	for _, h := range q.Items {
		if h.ID == id {
			return h, true
		}
	}
	return Hold{}, false
}

// Take removes a live hold for payment (the approval path).
func (q *HoldQueue) Take(id, t int64) Hold {
	i := q.find(id)
	if !q.Live(q.Items[i], t) {
		panic("hold: expired")
	}
	return q.remove(i)
}

// Cancel removes a hold, live or expired.
func (q *HoldQueue) Cancel(id int64) Hold { return q.remove(q.find(id)) }

// LiveSum is the total amount still held at t.
func (q *HoldQueue) LiveSum(t int64) int64 {
	sum := int64(0)
	for _, h := range q.Items {
		if q.Live(h, t) {
			sum += h.Amount
		}
	}
	return sum
}
