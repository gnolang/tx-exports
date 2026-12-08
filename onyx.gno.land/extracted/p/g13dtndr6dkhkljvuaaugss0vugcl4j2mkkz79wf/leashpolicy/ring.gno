package leashpolicy

import "time"

// SpendRecord is one SUCCESSFUL spend. Stored in its own ring so denial floods can never evict it.
type SpendRecord struct {
	At     time.Time
	Amount int64
}

type SpendRing struct {
	buf [SpendRingSize]SpendRecord
	n   int // total pushes ever
}

func (r *SpendRing) Push(s SpendRecord) {
	r.buf[r.n%SpendRingSize] = s
	r.n++
}

func (r *SpendRing) Len() int {
	if r.n < SpendRingSize {
		return r.n
	}
	return SpendRingSize
}

func (r *SpendRing) Slice() []SpendRecord {
	k := r.Len()
	out := make([]SpendRecord, 0, k)
	for i := r.n - k; i < r.n; i++ {
		out = append(out, r.buf[i%SpendRingSize])
	}
	return out
}

type DenialRing struct {
	buf [DenialRingSize]time.Time
	n   int
}

func (r *DenialRing) Push(t time.Time) {
	r.buf[r.n%DenialRingSize] = t
	r.n++
}

func (r *DenialRing) Reset() {
	r.buf = [DenialRingSize]time.Time{}
	r.n = 0
}

func (r *DenialRing) Slice() []time.Time {
	k := r.n
	if k > DenialRingSize {
		k = DenialRingSize
	}
	out := make([]time.Time, 0, k)
	for i := r.n - k; i < r.n; i++ {
		out = append(out, r.buf[i%DenialRingSize])
	}
	return out
}

// Attempt is one audit-log entry (approved or refused).
type Attempt struct {
	Seq    uint64
	At     time.Time
	Height int64
	To     address
	Amount int64
	Memo   string // already sanitized
	OK     bool
	Reason Reason
}

const AttemptLogSize = 50

type AttemptLog struct {
	buf [AttemptLogSize]Attempt
	n   uint64
}

// Push assigns Seq (1-based, monotonic) and returns it.
func (l *AttemptLog) Push(a Attempt) uint64 {
	l.n++
	a.Seq = l.n
	l.buf[(l.n-1)%AttemptLogSize] = a
	return a.Seq
}

func (l *AttemptLog) Total() uint64 { return l.n }

// Newest returns up to k entries, newest first.
func (l *AttemptLog) Newest(k int) []Attempt {
	have := int(l.n)
	if have > AttemptLogSize {
		have = AttemptLogSize
	}
	if k > have {
		k = have
	}
	out := make([]Attempt, 0, k)
	for i := 0; i < k; i++ {
		idx := (l.n - 1 - uint64(i)) % AttemptLogSize
		out = append(out, l.buf[idx])
	}
	return out
}
