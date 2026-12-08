// Package roundvote runs one time-boxed vote: a fixed list of choices, one
// ballot per address, and a winner once the deadline has passed.
//
// The clock is whatever the caller uses (block height or unix seconds);
// the package only compares numbers. Every operation is O(1) except Close,
// which is O(choices), so a round with ten thousand voters closes as
// cheaply as one with ten.
//
// The package keeps no global state. It returns errors and never panics,
// except in functions whose names start with Must.
package roundvote

import (
	"crypto/sha256"
	"errors"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

// Limits that keep rounds cheap.
const (
	MinChoices = 1
	MaxChoices = 32
)

var (
	ErrBadChoices    = errors.New("roundvote: number of choices must be between 1 and 32")
	ErrBadWindow     = errors.New("roundvote: deadline must be after start")
	ErrBadVoter      = errors.New("roundvote: voter address is invalid")
	ErrBadChoice     = errors.New("roundvote: choice is out of range")
	ErrNotStarted    = errors.New("roundvote: voting has not started")
	ErrDeadline      = errors.New("roundvote: voting has closed")
	ErrAlreadyVoted  = errors.New("roundvote: this address has already voted")
	ErrClosed        = errors.New("roundvote: round is already closed")
	ErrStillOpen     = errors.New("roundvote: round is still open")
	ErrBadLeaderPick = errors.New("roundvote: leader pick is out of range")
)

// Round is one vote. Create it with New; the zero value is not usable.
type Round struct {
	choices  int
	start    int64
	deadline int64
	counts   []int
	total    int
	ballots  *avl.Tree // voter address -> choice (int)
	order    *avl.Tree // zero-padded ballot number -> voter address
	digest   [32]byte
	closed   bool
	winner   int
}

// Ballot is a read-only copy of one vote.
type Ballot struct {
	Voter  address
	Choice int
}

// New opens a round with n choices that accepts votes while
// start <= now < deadline.
func New(n int, start, deadline int64) (*Round, error) {
	if n < MinChoices || n > MaxChoices {
		return nil, ErrBadChoices
	}
	if deadline <= start {
		return nil, ErrBadWindow
	}
	return &Round{
		choices:  n,
		start:    start,
		deadline: deadline,
		counts:   make([]int, n),
		ballots:  avl.NewTree(),
		order:    avl.NewTree(),
		winner:   -1,
	}, nil
}

// MustNew is New that panics on error.
func MustNew(n int, start, deadline int64) *Round {
	r, err := New(n, start, deadline)
	if err != nil {
		panic(err)
	}
	return r
}

// Vote records voter's ballot for choice at time now.
func (r *Round) Vote(voter address, choice int, now int64) error {
	if r.closed {
		return ErrClosed
	}
	if !voter.IsValid() {
		return ErrBadVoter
	}
	if choice < 0 || choice >= r.choices {
		return ErrBadChoice
	}
	if now < r.start {
		return ErrNotStarted
	}
	if now >= r.deadline {
		return ErrDeadline
	}
	key := voter.String()
	if r.ballots.Has(key) {
		return ErrAlreadyVoted
	}
	r.ballots.Set(key, choice)
	r.order.Set(pad(r.total), voter)
	r.counts[choice]++
	r.total++
	// The digest chains every ballot in order, so the final value commits
	// to who voted, for what, and in which order.
	r.digest = sha256.Sum256([]byte(string(r.digest[:]) + key + ":" + strconv.Itoa(choice)))
	return nil
}

// Close ends the round once now >= deadline. pick chooses among tied
// leaders: the winner is Leaders()[pick]. With a single leader pick must
// be 0. With no votes the round closes with no winner (Winner() == -1).
func (r *Round) Close(now int64, pick int) error {
	if r.closed {
		return ErrClosed
	}
	if now < r.deadline {
		return ErrStillOpen
	}
	if r.total > 0 {
		leaders := r.Leaders()
		if pick < 0 || pick >= len(leaders) {
			return ErrBadLeaderPick
		}
		r.winner = leaders[pick]
	}
	r.closed = true
	return nil
}

// Leaders returns the choices with the most votes, in ascending order.
// It is empty when nobody voted.
func (r *Round) Leaders() []int {
	if r.total == 0 {
		return []int{}
	}
	best := 0
	for _, c := range r.counts {
		if c > best {
			best = c
		}
	}
	out := []int{}
	for i, c := range r.counts {
		if c == best {
			out = append(out, i)
		}
	}
	return out
}

// Ballot returns voter's choice, if any.
func (r *Round) Ballot(voter address) (int, bool) {
	v := r.ballots.Get(voter.String())
	if v == nil {
		return -1, false
	}
	return v.(int), true
}

// Ballots returns up to limit ballots in voting order, starting at offset.
func (r *Round) Ballots(offset, limit int) []Ballot {
	out := []Ballot{}
	if offset < 0 || limit <= 0 {
		return out
	}
	r.order.IterateByOffset(offset, limit, func(_ string, v any) bool {
		voter := v.(address)
		c, _ := r.Ballot(voter)
		out = append(out, Ballot{Voter: voter, Choice: c})
		return false
	})
	return out
}

// Counts returns a copy of the per-choice tally.
func (r *Round) Counts() []int {
	out := make([]int, len(r.counts))
	copy(out, r.counts)
	return out
}

// Choices returns the number of choices.
func (r *Round) Choices() int { return r.choices }

// Total returns the number of ballots cast.
func (r *Round) Total() int { return r.total }

// Start returns the opening time.
func (r *Round) Start() int64 { return r.start }

// Deadline returns the closing time.
func (r *Round) Deadline() int64 { return r.deadline }

// Open reports whether a vote at time now would be accepted by the clock.
func (r *Round) Open(now int64) bool {
	return !r.closed && now >= r.start && now < r.deadline
}

// Expired reports whether the deadline has passed but the round is not closed.
func (r *Round) Expired(now int64) bool { return !r.closed && now >= r.deadline }

// Closed reports whether Close has succeeded.
func (r *Round) Closed() bool { return r.closed }

// Winner returns the winning choice, or -1 if open or nobody voted.
func (r *Round) Winner() int { return r.winner }

// Digest returns the hex running hash of all ballots so far.
func (r *Round) Digest() string {
	const digits = "0123456789abcdef"
	out := make([]byte, 64)
	for i, c := range r.digest {
		out[i*2] = digits[c>>4]
		out[i*2+1] = digits[c&0x0f]
	}
	return string(out)
}

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
