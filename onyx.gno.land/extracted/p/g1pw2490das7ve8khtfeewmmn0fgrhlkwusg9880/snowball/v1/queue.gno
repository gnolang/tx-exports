package snowball

// Request is one queued withdrawal: Assets GNS owed to Owner from ReadyAt on.
type Request struct {
	ID      int64
	Owner   address
	Assets  int64
	ReadyAt int64
}

// Queue holds withdrawals waiting for GnoSwap's unstaking lockup. It pays strictly in
// order: a later request never jumps an earlier one.
type Queue struct {
	items  []Request
	head   int // index of the oldest waiting request; items before it are paid
	nextID int64
	total  int64
}

// Push adds a request and returns it.
func (q *Queue) Push(owner address, assets, readyAt int64) Request {
	if assets <= 0 {
		panic("snowball: withdrawal must be positive")
	}
	q.nextID++
	r := Request{ID: q.nextID, Owner: owner, Assets: assets, ReadyAt: readyAt}
	q.items = append(q.items, r)
	q.total += assets
	return r
}

// Release removes and returns, in order, at most max requests that are ready at now and
// fit in budget. It stops at the first request that is not ready or not covered. The
// max keeps one call's gas bounded however long the queue grows.
func (q *Queue) Release(now, budget int64, max int) []Request {
	var out []Request
	for q.head < len(q.items) && len(out) < max {
		r := q.items[q.head]
		if r.ReadyAt > now || r.Assets > budget {
			break
		}
		budget -= r.Assets
		q.total -= r.Assets
		out = append(out, r)
		q.head++
	}
	// Drop paid requests only once they are most of the slice, so the copy is rare.
	if q.head > 32 && q.head*2 > len(q.items) {
		q.items = append([]Request{}, q.items[q.head:]...)
		q.head = 0
	}
	return out
}

// Len is how many requests wait.
func (q *Queue) Len() int { return len(q.items) - q.head }

// Total is the GNS owed to all waiting requests.
func (q *Queue) Total() int64 { return q.total }

// Of returns owner's waiting requests, oldest first.
func (q *Queue) Of(owner address) []Request {
	var out []Request
	for _, r := range q.items[q.head:] {
		if r.Owner == owner {
			out = append(out, r)
		}
	}
	return out
}

// All returns every waiting request, oldest first.
func (q *Queue) All() []Request { return append([]Request{}, q.items[q.head:]...) }
