// Package core holds the rules of a Roundboard: who may post, take, finish,
// withdraw or release a hand-off, and when a lease ends.
//
// It has no dependency on the chain. Every function takes the current height
// as an argument, so the rules are unit-tested without a network and behave
// the same on every chain.
//
// A board stores identifiers, digests and heights only. Never put content in
// Ref, Digest or Result: they name or hash something kept somewhere else.
package core

import "errors"

// Status is the life-cycle state of a record.
type Status int

const (
	// Open is posted and waiting for a seat to take it.
	Open Status = iota
	// Active is taken; the lease runs until LeaseUntil.
	Active
	// Done is finished by the taker; Result holds the digest of the outcome.
	Done
	// Cancelled is withdrawn by the poster while it was Open.
	Cancelled
)

// String returns the name used on the board's pages.
func (s Status) String() string {
	switch s {
	case Open:
		return "Open"
	case Active:
		return "Active"
	case Done:
		return "Done"
	case Cancelled:
		return "Cancelled"
	}
	return "Unknown"
}

var (
	ErrSeatTaken    = errors.New("seat code is already registered")
	ErrNoSuchSeat   = errors.New("no such seat")
	ErrBadCode      = errors.New("seat code must be 3 to 24 characters: lowercase letters, digits or hyphen")
	ErrBadRef       = errors.New("reference must be 1 to 64 characters: lowercase letters, digits, dot, hyphen, colon or underscore")
	ErrBadDigest    = errors.New("digest must be 64 lowercase hex characters")
	ErrBadLease     = errors.New("lease must be between 1 and 1000000 blocks")
	ErrNoSuchRecord = errors.New("no such record")
	ErrNotOpen      = errors.New("record is not open")
	ErrNotActive    = errors.New("record is not being worked on")
	ErrWrongSeat    = errors.New("another seat owns this record")
	ErrSameSeat     = errors.New("a seat cannot take its own record")
	ErrLeaseOver    = errors.New("lease has ended; this seat no longer holds the record")
)

// Seat is one participant of the board, named by a short neutral code.
type Seat struct {
	ID     int64
	Code   string
	Joined int64
}

// Record is one hand-off. Taker is 0 while nobody holds the lease.
type Record struct {
	ID         int64
	Ref        string
	Digest     string
	Poster     int64
	Taker      int64
	Status     Status
	Posted     int64
	Accepted   int64
	Closed     int64
	Lease      int64 // length of one lease in blocks, fixed at Post
	LeaseUntil int64
	Result     string
	Bounces    int64 // leases that ended without a result
}

// Tally is what one seat has done so far. It keeps counting after a record
// goes back to the queue, which clears the record's Taker.
type Tally struct {
	Posts   int64
	Cancels int64
	Takes   int64
	Dones   int64
	Bounces int64
}

// Board is the whole state. Zero value is an empty board ready to use.
// Records are never removed, so the record with id n sits at index n-1, and
// so does the tally of the seat with id n.
type Board struct {
	NextID  int64
	Seats   []Seat
	Records []Record
	Count   []Tally
}

// Register adds a seat with an unused code. The caller is responsible for
// mapping an account to its seat.
func (b *Board) Register(code string, height int64) (Seat, error) {
	if !ValidCode(code) {
		return Seat{}, ErrBadCode
	}
	if _, ok := b.SeatByCode(code); ok {
		return Seat{}, ErrSeatTaken
	}
	seat := Seat{ID: int64(len(b.Seats) + 1), Code: code, Joined: height}
	b.Seats = append(b.Seats, seat)
	b.Count = append(b.Count, Tally{})
	return seat, nil
}

// SeatByCode returns the seat with that code.
func (b *Board) SeatByCode(code string) (Seat, bool) {
	for _, s := range b.Seats {
		if s.Code == code {
			return s, true
		}
	}
	return Seat{}, false
}

// SeatByID returns the seat with that id.
func (b *Board) SeatByID(id int64) (Seat, bool) {
	if id < 1 || id > int64(len(b.Seats)) {
		return Seat{}, false
	}
	return b.Seats[id-1], true
}

// Post adds a record to the open queue. leaseBlocks is how long a taker may
// hold the record before it returns to the queue.
func (b *Board) Post(poster int64, ref string, digest string, leaseBlocks int64, height int64) (Record, error) {
	if _, ok := b.SeatByID(poster); !ok {
		return Record{}, ErrNoSuchSeat
	}
	if !ValidRef(ref) {
		return Record{}, ErrBadRef
	}
	if !ValidDigest(digest) {
		return Record{}, ErrBadDigest
	}
	if leaseBlocks < 1 || leaseBlocks > 1000000 {
		return Record{}, ErrBadLease
	}
	rec := Record{
		ID:     b.NextID + 1,
		Ref:    ref,
		Digest: digest,
		Poster: poster,
		Status: Open,
		Posted: height,
		Lease:  leaseBlocks,
	}
	b.NextID = rec.ID
	b.Records = append(b.Records, rec)
	b.Count[poster-1].Posts++
	return rec, nil
}

// Cancel withdraws an open record. Only the poster can. A record whose
// lease has ended counts as a bounce for the seat that held it.
func (b *Board) Cancel(poster int64, id int64, height int64) (Record, error) {
	rec, ok := b.record(id)
	if !ok {
		return Record{}, ErrNoSuchRecord
	}
	if rec.Poster != poster {
		return Record{}, ErrWrongSeat
	}
	if rec.Status != Open && !(rec.Status == Active && height > rec.LeaseUntil) {
		return Record{}, ErrNotOpen
	}
	b.expire(rec, height)
	rec.Status = Cancelled
	rec.Closed = height
	b.Count[poster-1].Cancels++
	return *rec, nil
}

// Accept takes an open record. The lease runs for Lease blocks. A record
// whose lease has ended goes back to the queue first, so any seat but the
// poster can take it, including the seat whose lease ended.
func (b *Board) Accept(taker int64, id int64, height int64) (Record, error) {
	if _, ok := b.SeatByID(taker); !ok {
		return Record{}, ErrNoSuchSeat
	}
	rec, ok := b.record(id)
	if !ok {
		return Record{}, ErrNoSuchRecord
	}
	if rec.Poster == taker {
		return Record{}, ErrSameSeat
	}
	if rec.Status != Open && rec.Status != Active {
		return Record{}, ErrNotOpen
	}
	b.expire(rec, height)
	if rec.Status != Open {
		return Record{}, ErrNotOpen
	}
	rec.Status = Active
	rec.Taker = taker
	rec.Accepted = height
	rec.LeaseUntil = height + rec.Lease
	b.Count[taker-1].Takes++
	return *rec, nil
}

// Release gives an active record back to the queue before the lease ends.
// Only the taker can. A release is not a bounce.
func (b *Board) Release(taker int64, id int64, height int64) (Record, error) {
	rec, ok := b.record(id)
	if !ok {
		return Record{}, ErrNoSuchRecord
	}
	if rec.Status != Active {
		return Record{}, ErrNotActive
	}
	if rec.Taker != taker {
		return Record{}, ErrWrongSeat
	}
	if height > rec.LeaseUntil {
		return Record{}, ErrLeaseOver
	}
	b.requeue(rec, false)
	return *rec, nil
}

// Done finishes an active record with the digest of the outcome.
// Only the taker can, before the lease ends.
func (b *Board) Done(taker int64, id int64, result string, height int64) (Record, error) {
	if !ValidDigest(result) {
		return Record{}, ErrBadDigest
	}
	rec, ok := b.record(id)
	if !ok {
		return Record{}, ErrNoSuchRecord
	}
	if rec.Status != Active {
		return Record{}, ErrNotActive
	}
	if rec.Taker != taker {
		return Record{}, ErrWrongSeat
	}
	if height > rec.LeaseUntil {
		return Record{}, ErrLeaseOver
	}
	rec.Status = Done
	rec.Result = result
	rec.Closed = height
	rec.LeaseUntil = 0
	b.Count[taker-1].Dones++
	return *rec, nil
}

// Sweep returns to the queue every active record whose lease has ended,
// oldest first. It returns how many were requeued.
func (b *Board) Sweep(height int64) int {
	n := 0
	for i := range b.Records {
		rec := &b.Records[i]
		if rec.Status == Active && height > rec.LeaseUntil {
			b.requeue(rec, true)
			n++
		}
	}
	return n
}

// record returns a pointer into the board's storage, for internal mutation.
func (b *Board) record(id int64) (*Record, bool) {
	if id < 1 || id > int64(len(b.Records)) {
		return nil, false
	}
	return &b.Records[id-1], true
}

// expire requeues a record whose lease has ended. It runs on the way to a
// change, never on a refused call, so nobody acts on a lease that is
// already over and a refusal leaves the board exactly as it was.
func (b *Board) expire(rec *Record, height int64) {
	if rec.Status == Active && height > rec.LeaseUntil {
		b.requeue(rec, true)
	}
}

func (b *Board) requeue(rec *Record, bounced bool) {
	if bounced {
		rec.Bounces++
		b.Count[rec.Taker-1].Bounces++
	}
	rec.Status = Open
	rec.Taker = 0
	rec.LeaseUntil = 0
}
