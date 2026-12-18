package readfirst

import (
	"time"

	"gno.land/p/nym-readfirst000/review/v0"
)

// seat is one drawn reviewer or juror in a round.
type seat struct {
	Addr      address
	Commit    string
	Revealed  bool
	Verdict   review.Verdict
	CodeHash  string
	Checklist string
	Note      string
}

// round is a commit-reveal vote among drawn seats. Its phases follow from
// the clock and the seats, so no transaction is needed to move it on:
//
//	commit: until every seat has committed or CommitDeadline passes
//	reveal: then until every committed seat has revealed or the reveal
//	        deadline passes
//	done:   then; anyone can finalize
type round struct {
	Seats          []*seat
	DrawnAt        time.Time
	CommitDeadline time.Time
	RevealDeadline time.Time // set early when the last seat commits
}

func newRound(addrs []address) *round {
	p := Network()
	now := time.Now()
	r := &round{DrawnAt: now, CommitDeadline: now.Add(p.CommitWindow)}
	for _, a := range addrs {
		r.Seats = append(r.Seats, &seat{Addr: a})
		rv := getReviewer(a)
		rv.ActiveSeats++
		rv.Seated++
	}
	return r
}

func (r *round) seatOf(a address) *seat {
	for _, s := range r.Seats {
		if s.Addr == a {
			return s
		}
	}
	return nil
}

func (r *round) allCommitted() bool {
	for _, s := range r.Seats {
		if s.Commit == "" {
			return false
		}
	}
	return true
}

func (r *round) revealDeadline() time.Time {
	if !r.RevealDeadline.IsZero() {
		return r.RevealDeadline
	}
	return r.CommitDeadline.Add(Network().RevealWindow)
}

func (r *round) commitOpen() bool {
	return !r.allCommitted() && !time.Now().After(r.CommitDeadline)
}

func (r *round) revealOpen() bool {
	return !r.commitOpen() && !time.Now().After(r.revealDeadline())
}

func (r *round) done() bool {
	if r.commitOpen() {
		return false
	}
	if time.Now().After(r.revealDeadline()) {
		return true
	}
	for _, s := range r.Seats {
		if s.Commit != "" && !s.Revealed {
			return false
		}
	}
	return true
}

func (r *round) phase() string {
	switch {
	case r.commitOpen():
		return "commit"
	case !r.done():
		return "reveal"
	default:
		return "ready to finalize"
	}
}

func (r *round) commit(a address, hash string) {
	s := r.seatOf(a)
	if s == nil {
		panic("you do not hold a seat in this round")
	}
	if !r.commitOpen() {
		panic("the commit phase is over")
	}
	if s.Commit != "" {
		panic("already committed")
	}
	if review.ValidateCodeHash(hash) != nil {
		panic("commit must be a 64-character lowercase hex sha256")
	}
	s.Commit = hash
	entropy = mix(entropy, "commit", hash)
	if r.allCommitted() {
		r.RevealDeadline = time.Now().Add(Network().RevealWindow)
	}
}

// reveal checks the reveal against the commit and records it.
func (r *round) reveal(a address, expected string, s *seat, v review.Verdict, codeHash, checklist, note, salt string) {
	if !r.revealOpen() {
		panic("the reveal phase is not open")
	}
	if s.Commit == "" {
		panic("no commit to reveal")
	}
	if s.Revealed {
		panic("already revealed")
	}
	if expected != s.Commit {
		panic("reveal does not match the commit")
	}
	s.Revealed = true
	s.Verdict = v
	s.CodeHash = codeHash
	s.Checklist = checklist
	s.Note = note
	entropy = mix(entropy, "reveal", salt)
}

// close frees the seats, counts each seat's record, and returns the
// decision with the seats that voted for it. Seats that never committed
// or never revealed lose MissBps of their stake; the total is returned.
func (r *round) close(quorum int) (decision review.Vote, ok bool, majority []address, missed int64) {
	var votes []review.Vote
	for _, s := range r.Seats {
		if s.Revealed {
			votes = append(votes, review.Vote{s.Verdict, s.CodeHash})
		}
	}
	decision, ok = review.Tally(votes, quorum)
	bps := Network().MissBps
	for _, s := range r.Seats {
		rv := getReviewer(s.Addr)
		rv.ActiveSeats--
		switch {
		case !s.Revealed:
			rv.Missed++
			missed += slash(rv, bps)
		case ok && s.Verdict == decision.Verdict && s.CodeHash == decision.CodeHash:
			rv.Agreed++
			majority = append(majority, s.Addr)
		}
	}
	return decision, ok, majority, missed
}
