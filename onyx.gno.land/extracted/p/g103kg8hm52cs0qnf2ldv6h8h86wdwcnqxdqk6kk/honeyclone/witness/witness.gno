// Package witness holds the rules of one round: several people test the same
// code apart from each other, and an alert needs three identical answers.
//
// Nobody can copy: each person first locks a sealed answer, and answers are
// opened only when nobody can join any more.
//
// It knows nothing about coins or wallets. Every method checks everything
// before it changes anything.
package witness

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

const (
	Need = 3 // identical answers for a result
	Most = 5 // people in one round

	Nothing = "none" // the answer of someone who saw nothing
)

// Times never change during the life of a round. Seconds.
type Times struct {
	Join, Open int64
}

type seat struct {
	who, sealed, answer string
}

// Round is one test of one exact version of some code. Keep it private in the
// realm that owns it.
type Round struct {
	times  Times
	start  int64
	open   int64 // when the answers could start to be opened, 0 before
	seats  []*seat
	closed bool
	result string
}

func New(t Times, now int64) *Round {
	must(t.Join > 0 && t.Open > 0, "wrong times")
	return &Round{times: t, start: now}
}

// Seal is what a person locks first. salt must be random and secret.
func Seal(realmPath, circle, tree string, round int, who, answer, salt string) string {
	out := ""
	for _, p := range []string{"HONEYCLONE/SEAL/1", realmPath, circle, tree, strconv.Itoa(round), who, answer, salt} {
		out += strconv.Itoa(len(p)) + ":" + p + ","
	}
	h := sha256.Sum256([]byte(out))
	return hex.EncodeToString(h[:])
}

// Phase: join, open, ready (to be closed) or closed.
func (r *Round) Phase(now int64) string {
	switch {
	case r.closed:
		return "closed"
	case len(r.seats) == Most:
		if r.allOpen() || now >= r.open+r.times.Open {
			return "ready"
		}
		return "open"
	case now < r.start+r.times.Join:
		return "join"
	case len(r.seats) < Need:
		return "ready"
	case r.allOpen() || now >= r.start+r.times.Join+r.times.Open:
		return "ready"
	}
	return "open"
}

func (r *Round) Join(who, sealed string, now int64) {
	must(r.Phase(now) == "join", "nobody can join now")
	must(IsHex(sealed, 64), "a sealed answer has 64 characters, 0-9 and a-f")
	must(who != "" && r.find(who) == nil, "you have already joined")
	for _, s := range r.seats {
		must(s.sealed != sealed, "this sealed answer was already used")
	}
	r.seats = append(r.seats, &seat{who: who, sealed: sealed})
	if len(r.seats) == Most {
		r.open = now
	}
}

// Open shows an answer. seal is Seal(...) of what the person now tells.
func (r *Round) Open(who, answer, seal string, now int64) {
	must(r.Phase(now) == "open", "answers cannot be opened now")
	s := r.find(who)
	must(s != nil, "you are not in this round")
	must(s.answer == "", "already opened")
	must(GoodAnswer(answer), "wrong answer format")
	must(s.sealed == seal, "this is not the answer you sealed")
	s.answer = answer
}

// Close ends the round and gives the answer that three people share, or "".
func (r *Round) Close(now int64) string {
	must(r.Phase(now) == "ready", "this round is not over")
	r.closed = true
	for _, s := range r.seats {
		if s.answer != "" && len(r.With(s.answer)) >= Need {
			r.result = s.answer
			break
		}
	}
	return r.result
}

func (r *Round) Result() string { return r.result }
func (r *Round) Size() int      { return len(r.seats) }

// With lists the people who gave this answer. "" gives those who never opened.
func (r *Round) With(answer string) []string {
	out := []string{}
	for _, s := range r.seats {
		if s.answer == answer {
			out = append(out, s.who)
		}
	}
	return out
}

// People lists everyone, in order of arrival.
func (r *Round) People() []string {
	out := []string{}
	for _, s := range r.seats {
		out = append(out, s.who)
	}
	return out
}

func (r *Round) find(who string) *seat {
	for _, s := range r.seats {
		if s.who == who {
			return s
		}
	}
	return nil
}

func (r *Round) allOpen() bool {
	for _, s := range r.seats {
		if s.answer == "" {
			return false
		}
	}
	return true
}

// GoodAnswer accepts a short list of facts, such as "read:.ssh/id_ed25519".
// The few allowed characters cannot break a page or a JSON text.
func GoodAnswer(s string) bool {
	if len(s) == 0 || len(s) > 200 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '.' || c == '/' || c == ':' || c == ',' || c == '-' || c == '_') {
			return false
		}
	}
	return true
}

// IsHex reports whether s is exactly n lowercase hexadecimal characters.
func IsHex(s string, n int) bool {
	if len(s) != n {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func must(ok bool, why string) {
	if !ok {
		panic(why)
	}
}
