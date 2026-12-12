// Package replay is the noisy world's replay of Axelrod's ecological
// tournament (The Evolution of Cooperation, 1984, chapter 2), once for every
// entry of the noisy league (gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league), from
// generation 0: the 15 programs of 1980 and the entry, in equal shares (1/16
// each), for Gens generations, with the payoffs of their noisy league matches
// (one match per pair, where every move has a 1% chance of being misread by
// the opponent). Each run is the 1984 experiment with the entry as a
// sixteenth entrant; every entry starts from the same world, so the runs rank
// the entries against each other. The same runs without noise are
// gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecology/v2; this realm's code is that realm's, reading
// the noisy league instead of the clean one.
//
// Each generation every program's share is re-weighted by its score against
// the population by the discrete replicator rule
//
//	share_i' = share_i * f_i / sum_k share_k * f_k,   f_i = sum_j share_j * pay(i, j)
//
// in the integer arithmetic of the replicator package (gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator).
// Play, which anyone may call, runs the queue: at most Budget/(16*16)
// generations per transaction (all 1,000 of a run fit in one). The realm has no
// admin key; it reads the league only through the league's exported functions.
package replay

import (
	"chain/runtime"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator"
	ecoleague "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league"
)

const (
	// Legends is the number of programs of 1980: league members 0 to 14.
	Legends = 15
	// Size is the population of one run: the 15 programs of 1980 and the entry.
	Size = Legends + 1
	// Gens is the length of a run, in generations.
	Gens = 1000
	// Every is the interval, in generations, of a run's recorded history.
	Every = 10
	// ExtinctBelow: a program whose share falls below one in a million is
	// extinct from that generation on, unless it climbs back above it.
	ExtinctBelow = replicator.One / 1000000
	// Budget bounds one Play transaction: generations * Size * Size <= Budget.
	Budget = 256000
	// TFT is Tit for Tat's index in a run (and in the league): 1980/tft.
	TFT = 0
)

// run is one entry's replay. Programs 0 to 14 are the league's members 0 to
// 14 (the 15 of 1980, in the league's order); program 15 is the entry.
type run struct {
	L                int // the entry's index in the league
	ID, Name, Author string
	Ours             bool
	Queued           int64 // block this realm queued the run
	Finished         int64 // block its last generation ran; 0 before
	Plays            int   // Play transactions that ran some of its generations
	gen              int
	shares           []uint64
	peak             []uint64
	peakGen          []int
	below            []int    // generation each program fell below ExtinctBelow and stayed there; -1 while above
	hist             []string // one record every Every generations from 0: Size shares in 1/65535, 2 bytes each
}

var (
	runs  []*run
	index = map[string]int{} // entry id -> index in runs
	seen  int                // league members looked at so far
	next  int                // first run not finished
	plays int                // Play transactions that ran generations
)

// Play queues the league's new entries and runs up to max generations of the
// queue, oldest entry first, within Budget. It returns how many generations
// are left in the queue. Anyone may call it.
func Play(cur realm, max int) int {
	sync()
	if lim := Budget / (Size * Size); max > lim {
		max = lim
	}
	if max < 1 {
		max = 1
	}
	h := runtime.ChainHeight()
	ran := false
	for next < len(runs) && max > 0 {
		r := runs[next]
		pay := matrix(r.L)
		k := Gens - r.gen
		if k > max {
			k = max
		}
		for i := 0; i < k; i++ {
			r.step(pay)
		}
		max -= k
		r.Plays++
		ran = true
		if r.gen == Gens {
			r.Finished = h
			next++
		}
	}
	if ran {
		plays++
	}
	return Left()
}

// Left returns the generations left to run in the queue (after the entries
// the league has finished since the last Play are queued, which Play does).
func Left() int {
	n := 0
	for _, r := range runs[next:] {
		n += Gens - r.gen
	}
	return n
}

// sync queues every entry that has played all its league matches since the
// last call; one benched before that never runs.
func sync() {
	d := ecoleague.Done()
	if seen < Legends {
		if d < Legends {
			return
		}
		seen = Legends
	}
	for ; seen < d; seen++ {
		in := ecoleague.Get(seen)
		if in.Benched != 0 {
			continue
		}
		r := newRun(seen, in.ID, in.Name, in.Author, in.Ours)
		r.Queued = runtime.ChainHeight()
		index[in.ID] = len(runs)
		runs = append(runs, r)
	}
}

// ours reports whether the league labels r's entry as the builder's (read
// live, so a later Mark counts).
func ours(r *run) bool { return ecoleague.Get(r.L).Ours }

func newRun(l int, id, name, author string, ours bool) *run {
	r := &run{L: l, ID: id, Name: name, Author: author, Ours: ours, shares: replicator.Equal(Size)}
	r.peak = append([]uint64{}, r.shares...)
	r.peakGen = make([]int, Size)
	r.below = make([]int, Size)
	for k := range r.below {
		r.below[k] = -1
	}
	r.snap()
	return r
}

// step runs one generation and records it.
func (r *run) step(pay [][]uint64) {
	replicator.Step(r.shares, pay)
	r.gen++
	for k, s := range r.shares {
		if s > r.peak[k] {
			r.peak[k], r.peakGen[k] = s, r.gen
		}
		if s < ExtinctBelow {
			if r.below[k] < 0 {
				r.below[k] = r.gen
			}
		} else {
			r.below[k] = -1
		}
	}
	if r.gen%Every == 0 {
		r.snap()
	}
}

func (r *run) snap() {
	b := make([]byte, 2*Size)
	for k, x := range r.shares {
		v := q16(x)
		b[2*k], b[2*k+1] = byte(v>>8), byte(v)
	}
	r.hist = append(r.hist, string(b))
}

// q16 is a share in 1/65535 of the population, rounded to nearest.
func q16(x uint64) uint64 {
	return (x*65535 + replicator.One/2) >> 40
}

// member is the league index of program k of a run whose entry is league member l.
func member(k, l int) int {
	if k < Legends {
		return k
	}
	return l
}

// matrix reads, from the league's stored results, the points per move of
// every program of the run against every other (0 for a match not played).
func matrix(l int) [][]uint64 {
	pay := make([][]uint64, Size)
	for a := 0; a < Size; a++ {
		pts, mv := ecoleague.Row(member(a, l))
		pay[a] = make([]uint64, Size)
		for b := 0; b < Size; b++ {
			j := member(b, l)
			if j < len(mv) && mv[j] > 0 {
				pay[a][b] = replicator.PerMove(pts[j], int64(mv[j]))
			}
		}
	}
	return pay
}

// order returns the run's programs, best first: by share at the run's
// current generation; on a tie (two extinct programs, say) the one that went
// extinct later first, then the lower index.
func (r *run) order() []int {
	o := make([]int, Size)
	for i := range o {
		o[i] = i
	}
	better := func(a, b int) bool {
		if r.shares[a] != r.shares[b] {
			return r.shares[a] > r.shares[b]
		}
		ea, eb := r.below[a], r.below[b]
		if ea != eb {
			return ea < 0 || (eb >= 0 && ea > eb)
		}
		return a < b
	}
	for i := 1; i < len(o); i++ {
		for j := i; j > 0 && better(o[j], o[j-1]); j-- {
			o[j], o[j-1] = o[j-1], o[j]
		}
	}
	return o
}

// rank returns program k's place in the run (1 is first).
func (r *run) rank(k int) int {
	for p, i := range r.order() {
		if i == k {
			return p + 1
		}
	}
	return 0
}
