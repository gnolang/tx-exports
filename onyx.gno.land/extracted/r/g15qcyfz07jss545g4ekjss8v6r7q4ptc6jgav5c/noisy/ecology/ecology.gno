// Package ecology is the noisy world: Axelrod's ecological tournament (The
// Evolution of Cooperation, 1984, chapter 2), on chain, with the matches of
// the noisy league, where every move has a 1% chance of being misread by the
// opponent (Axelrod's own noise run, 1984, pp. 182-183). Its code is the clean
// world's (gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecology/v1), reading the noisy league instead
// of the clean one. Every program of the league
// (gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league) lives in one shared population.
// Each generation every program's share is re-weighted by its score against
// the whole population, by the discrete replicator rule
//
//	share_i' = share_i * f_i / sum_k share_k * f_k,   f_i = sum_j share_j * pay(i, j)
//
// where pay(i, j) is the points per move i earned against j in their league
// match. So a program grows, takes over, or dies out.
//
// The 15 programs of 1980 are the founding population, in equal shares; the
// founding run is FoundingGens generations. After it, every program that has
// played all its league matches enters with EntryShare of the population
// (every other share shrinks in proportion) and the population runs RunGens
// more generations. Play, which anyone may call, does that work, at most
// Budget/(n*n) generations per transaction for n programs, so a long run is
// split across transactions. The maths is the replicator package
// (gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator): integers only, no floats in state.
// The realm has no admin key; it reads the league only through the league's
// exported functions.
package ecology

import (
	"chain/runtime"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator"
	ecoleague "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league"
)

const (
	// Founding is the size of the founding population: the 15 programs of 1980.
	Founding = 15
	// FoundingGens is the length of the founding run, in generations.
	FoundingGens = 1000
	// RunGens is how many generations follow each newcomer's entry.
	RunGens = 1000
	// Every is the interval, in generations, of the recorded history.
	Every = 10
	// EntryShare is a newcomer's share: 1% of the population.
	EntryShare = replicator.One / 100
	// ExtinctBelow: a program whose share falls below one in a million is
	// extinct from that generation on, unless it climbs back above it.
	ExtinctBelow = replicator.One / 1000000
	// Budget bounds one Play transaction: generations * n * n <= Budget.
	Budget = 160000
)

// prog is one program of the population, in the order it entered.
type prog struct {
	L          int // its index in the league
	ID, Name   string
	Author     string
	Legend     int
	Ours       bool
	StartGen   int
	StartShare uint64
	Peak       uint64
	PeakGen    int
	Below      int // generation it fell below ExtinctBelow and stayed there; -1 while above
	Taker      int // who took its share (an index of progs), fixed when it went extinct; -1 if none
	BenchedGen int // generation the league benched it; -1 if never
	Height     int64
	peakAt     string // everyone's shares at PeakGen, 8 bytes each, big-endian (shorter if others entered later)
}

var (
	progs    []*prog
	shares   []uint64
	gen      int
	target   int
	seen     int      // league members looked at so far
	hist     [][]string // recorded generations (see snap), in pages of PageSize records
	founding []uint64 // exact shares at generation FoundingGens of the founding run
	plays    int // Play transactions that ran generations
)

// Play brings in the league's new programs and runs up to max generations,
// within Budget. It returns how many generations of the current run are left.
// Anyone may call it.
func Play(cur realm, max int) int {
	sync()
	if len(progs) == 0 {
		panic("the population starts once the 15 programs of 1980 have played all their league matches: call the league's Play")
	}
	n := len(progs)
	if lim := Budget / (n * n); max > lim {
		max = lim
	}
	if max < 1 {
		max = 1
	}
	if gen < target {
		pay := matrix()
		pk := newPeaks()
		for k := 0; k < max && gen < target; k++ {
			replicator.Step(shares, pay)
			gen++
			pk.track()
			if gen%Every == 0 {
				snap()
			}
			if gen == FoundingGens && founding == nil {
				founding = append([]uint64{}, shares...)
			}
		}
		pk.save()
		plays++
	}
	return target - gen
}

// sync starts the population once the 15 programs of 1980 have played all
// their league matches, admits every program that has played all its matches
// since (after the founding run), and drops every program the league benched.
func sync() {
	d := ecoleague.Done()
	h := runtime.ChainHeight()
	if len(progs) == 0 {
		if d < Founding {
			return
		}
		shares = replicator.Equal(Founding)
		for i := 0; i < Founding; i++ {
			p := newProg(i, ecoleague.Get(i), h)
			p.StartShare, p.Peak = shares[i], shares[i]
			progs = append(progs, p)
		}
		for _, p := range progs {
			p.peakAt = pack(shares)
		}
		seen = Founding
		target = FoundingGens
		snap()
	}
	if gen >= FoundingGens {
		for ; seen < d; seen++ {
			in := ecoleague.Get(seen)
			if in.Benched != 0 {
				continue // benched before it played all its matches: never in the population
			}
			shares = replicator.Admit(shares, EntryShare)
			p := newProg(seen, in, h)
			p.StartGen, p.StartShare, p.Peak, p.PeakGen = gen, EntryShare, EntryShare, gen
			p.peakAt = pack(shares)
			progs = append(progs, p)
			target = gen + RunGens
			snap()
		}
	}
	for k, p := range progs {
		if p.BenchedGen < 0 && ecoleague.Get(p.L).Benched != 0 {
			if shares[k] < replicator.One {
				replicator.Drop(shares, k)
			}
			p.BenchedGen = gen
			snap()
		}
	}
}

// ours reports whether the league labels p as the builder's entry (read live,
// so a later Mark counts).
func ours(p *prog) bool {
	return p.Legend == 0 && ecoleague.Get(p.L).Ours
}

func newProg(i int, in ecoleague.Info, h int64) *prog {
	return &prog{L: i, ID: in.ID, Name: in.Name, Author: in.Author, Legend: in.Legend, Ours: in.Ours, Below: -1, Taker: -1, BenchedGen: -1, Height: h}
}

// matrix reads the league's points and moves for every pair of programs in
// the population and returns the payoffs per move (0 for a benched program).
func matrix() [][]uint64 {
	n := len(progs)
	pay := make([][]uint64, n)
	for k, p := range progs {
		pay[k] = make([]uint64, n)
		if p.BenchedGen >= 0 {
			continue
		}
		pts, mv := ecoleague.Row(p.L)
		for m, o := range progs {
			if o.BenchedGen < 0 && o.L < len(mv) && mv[o.L] > 0 {
				pay[k][m] = replicator.PerMove(pts[o.L], int64(mv[o.L]))
			}
		}
	}
	return pay
}

// peaks holds, during one Play, the shares at each program's latest peak
// in plain slices (a copy per new peak is cheap there); save packs the
// changed ones into the programs once per transaction.
type peaks struct {
	at    [][]uint64
	dirty []bool
}

func newPeaks() *peaks {
	return &peaks{at: make([][]uint64, len(progs)), dirty: make([]bool, len(progs))}
}

// track updates every program's peak and extinction after a generation.
func (pk *peaks) track() {
	for k, p := range progs {
		s := shares[k]
		if s > p.Peak {
			p.Peak, p.PeakGen = s, gen
			if pk.at[k] == nil {
				pk.at[k] = make([]uint64, len(shares))
			}
			copy(pk.at[k], shares)
			pk.dirty[k] = true
		}
		if s < ExtinctBelow && p.BenchedGen < 0 {
			if p.Below < 0 {
				p.Below = gen
				p.Taker = pk.taker(k)
			}
		} else if p.Below >= 0 {
			p.Below, p.Taker = -1, -1
		}
	}
}

func (pk *peaks) save() {
	for k, d := range pk.dirty {
		if d {
			progs[k].peakAt = pack(pk.at[k])
		}
	}
}

// taker returns who took program k's share: of the others, the program
// whose share grew the most (absolute share) between k's peak generation and
// now; -1 if none grew.
func (pk *peaks) taker(k int) int {
	var best uint64
	bi := -1
	for j, s := range shares {
		if j == k {
			continue
		}
		var was uint64
		if pk != nil && pk.dirty[k] {
			was = pk.at[k][j]
		} else {
			was = unpackAt(progs[k].peakAt, j)
		}
		if s > was && s-was > best {
			best, bi = s-was, j
		}
	}
	return bi
}

// PageSize is the number of records in one page of the history.
const PageSize = 100

// snap records the current generation: 4 bytes of generation, 1 byte of
// population size n, then each share in 1/65535 of the population (2 bytes).
func snap() {
	r := make([]byte, 5+2*len(shares))
	r[0], r[1], r[2], r[3], r[4] = byte(gen>>24), byte(gen>>16), byte(gen>>8), byte(gen), byte(len(shares))
	for k, x := range shares {
		v := q16(x)
		r[5+2*k], r[6+2*k] = byte(v>>8), byte(v)
	}
	if len(hist) == 0 || len(hist[len(hist)-1]) == PageSize {
		hist = append(hist, nil)
	}
	hist[len(hist)-1] = append(hist[len(hist)-1], string(r))
}

// q16 is a share in 1/65535 of the population, rounded to nearest.
func q16(x uint64) uint64 {
	return (x*65535 + replicator.One/2) >> 40
}

// nrec is the number of recorded generations.
func nrec() int {
	if len(hist) == 0 {
		return 0
	}
	return (len(hist)-1)*PageSize + len(hist[len(hist)-1])
}

// recAt returns record i: its generation and its population size.
func recAt(i int) (string, int, int) {
	c := hist[i/PageSize][i%PageSize]
	return c, int(c[0])<<24 | int(c[1])<<16 | int(c[2])<<8 | int(c[3]), int(c[4])
}

// valAt is program k's share in record c, in 1/65535 (0 if it had not entered).
func valAt(c string, k int) uint64 {
	if 7+2*k > len(c) {
		return 0
	}
	return uint64(c[5+2*k])<<8 | uint64(c[6+2*k])
}

// Gen returns the generations run so far and the current run's target.
func Gen() (int, int) { return gen, target }

// Share returns program k's current share, in units of replicator.One.
func Share(k int) uint64 { return shares[k] }

// pack writes shares as 8 bytes each, big-endian.
func pack(s []uint64) string {
	b := make([]byte, 8*len(s))
	for i, x := range s {
		for k := 0; k < 8; k++ {
			b[8*i+k] = byte(x >> (56 - 8*k))
		}
	}
	return string(b)
}

// unpackAt reads share j of a packed string, 0 past its end.
func unpackAt(p string, j int) uint64 {
	if 8*(j+1) > len(p) {
		return 0
	}
	var x uint64
	for k := 0; k < 8; k++ {
		x = x<<8 | uint64(p[8*j+k])
	}
	return x
}
