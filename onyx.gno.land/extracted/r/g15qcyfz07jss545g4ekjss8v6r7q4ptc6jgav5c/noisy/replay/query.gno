package replay

import (
	"strconv"
	"strings"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator"
	ecoleague "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league"
)

// StateJSON returns the queue: how many runs there are, how many finished,
// the generations left, and the constants.
func StateJSON() string {
	return "{\"runs\":" + itoa(len(runs)) + ",\"finished\":" + itoa(next) + ",\"left\":" + itoa(Left()) + ",\"plays\":" + itoa(plays) +
		",\"size\":" + itoa(Size) + ",\"gens\":" + itoa(Gens) + ",\"every\":" + itoa(Every) + ",\"budget\":" + itoa(Budget) +
		",\"gensPerPlay\":" + itoa(Budget/(Size*Size)) + ",\"extinctBelow\":" + replicator.Fixed(ExtinctBelow, 6) +
		",\"leagueDone\":" + itoa(ecoleague.Done()) + ",\"queued\":" + itoa(seen) + "}"
}

// ReplayJSON returns one entry's run (by league id), with every program's
// recorded share (rows: [generation, share of program 0, ..., of program 15]
// in 1/65535, every Every generations).
func ReplayJSON(id string) string {
	i, ok := index[id]
	if !ok {
		panic("no run for " + id + " (it runs once the entry has played all its league matches and someone calls Play)")
	}
	return runJSON(runs[i], true)
}

// BoardJSON returns every finished run, best first: by the entry's share at
// the end of its own run (ties: extinct later first, then league order), and
// the runs still queued.
func BoardJSON() string {
	fin := board()
	var b strings.Builder
	b.WriteString("{\"size\":" + itoa(Size) + ",\"gens\":" + itoa(Gens) + ",\"left\":" + itoa(Left()) + ",\"entries\":[")
	for p, r := range fin {
		if p > 0 {
			b.WriteString(",")
		}
		b.WriteString("{\"place\":" + itoa(p+1) + "," + head(r) + "}")
	}
	b.WriteString("],\"queue\":[")
	for p, r := range runs[next:] {
		if p > 0 {
			b.WriteString(",")
		}
		b.WriteString("{\"id\":" + q(r.ID) + ",\"name\":" + q(r.Name) + ",\"gen\":" + itoa(r.gen) + "}")
	}
	b.WriteString("]}")
	return b.String()
}

// head is a run's summary fields (no braces).
func head(r *run) string {
	o := r.order()
	rk := make([]int, Size)
	for p, k := range o {
		rk[k] = p + 1
	}
	benched := r.L >= 0 && ecoleague.Get(r.L).Benched != 0
	return "\"id\":" + q(r.ID) + ",\"name\":" + q(r.Name) + ",\"author\":" + q(r.Author) + ",\"ours\":" + strconv.FormatBool(ours(r)) +
		",\"league\":" + itoa(r.L) + ",\"benched\":" + strconv.FormatBool(benched) + ",\"queued\":" + i64(r.Queued) + ",\"finished\":" + i64(r.Finished) +
		",\"plays\":" + itoa(r.Plays) + ",\"gen\":" + itoa(r.gen) + ",\"gens\":" + itoa(Gens) + ",\"done\":" + strconv.FormatBool(r.gen == Gens) +
		",\"rank\":" + itoa(rk[Legends]) + ",\"of\":" + itoa(Size) +
		",\"share\":" + replicator.Fixed(r.shares[Legends], 9) + ",\"peak\":" + replicator.Fixed(r.peak[Legends], 9) + ",\"peakGen\":" + itoa(r.peakGen[Legends]) +
		",\"extinctGen\":" + itoa(r.below[Legends]) +
		",\"tft\":{\"share\":" + replicator.Fixed(r.shares[TFT], 9) + ",\"rank\":" + itoa(rk[TFT]) + ",\"peak\":" + replicator.Fixed(r.peak[TFT], 9) + ",\"peakGen\":" + itoa(r.peakGen[TFT]) + "}" +
		",\"winner\":" + itoa(o[0])
}

// runJSON is a run: its summary, its 16 programs, and (rows) its history.
func runJSON(r *run, rows bool) string {
	rk := make([]int, Size)
	for p, k := range r.order() {
		rk[k] = p + 1
	}
	var b strings.Builder
	b.WriteString("{" + head(r) + ",\"programs\":[")
	for k := 0; k < Size; k++ {
		if k > 0 {
			b.WriteString(",")
		}
		id, name := r.ID, r.Name
		if k < Legends {
			in := ecoleague.Get(k)
			id, name = in.ID, in.Name
		}
		b.WriteString("{\"k\":" + itoa(k) + ",\"id\":" + q(id) + ",\"name\":" + q(name) + ",\"share\":" + replicator.Fixed(r.shares[k], 9) +
			",\"peak\":" + replicator.Fixed(r.peak[k], 9) + ",\"peakGen\":" + itoa(r.peakGen[k]) + ",\"extinctGen\":" + itoa(r.below[k]) + ",\"rank\":" + itoa(rk[k]) + "}")
	}
	b.WriteString("],\"unit\":65535,\"every\":" + itoa(Every))
	if rows {
		b.WriteString(",\"rows\":[")
		for i, c := range r.hist {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString("[" + itoa(i*Every))
			for k := 0; k < Size; k++ {
				b.WriteString("," + strconv.FormatUint(uint64(c[2*k])<<8|uint64(c[2*k+1]), 10))
			}
			b.WriteString("]")
		}
		b.WriteString("]")
	}
	b.WriteString("}")
	return b.String()
}

// Forecast runs the replay of the program at path off the record, with the
// matches of the league's Forecast (a forecast seed, not the seed the league
// will draw), and stores nothing (free with vm/qeval).
func Forecast(path string) string {
	t := ecoleague.Forecast(path)
	return TrialJSON(t.ID, t.Name, t.Opp, t.Mine, t.Theirs, t.Moves, t.Self, t.SelfMoves)
}

// TrialJSON runs the replay of a program from its matches (the fields of a
// league Trial: against each member opp[x] it earned mine[x] points and the
// member theirs[x], in moves[x] moves; against itself self points in
// selfMoves) and returns the run as ReplayJSON does, with "forecast":true.
// Legend against legend comes from the league's stored results, as in Play,
// and the generations run through the same step. It stores nothing.
func TrialJSON(id, name string, opp []int, mine, theirs []int64, moves []int, self int64, selfMoves int) string {
	pay := matrix(0) // rows and columns 0 to 14: the legends' stored results
	for b := 0; b < Size; b++ {
		pay[Legends][b] = 0
		pay[b][Legends] = 0
	}
	for x, j := range opp {
		if j < Legends {
			pay[Legends][j] = replicator.PerMove(mine[x], int64(moves[x]))
			pay[j][Legends] = replicator.PerMove(theirs[x], int64(moves[x]))
		}
	}
	pay[Legends][Legends] = replicator.PerMove(self, int64(selfMoves))
	r := newRun(-1, id, name, "", false)
	for r.gen < Gens {
		r.step(pay)
	}
	s := runJSON(r, true)
	return "{\"forecast\":true,\"note\":\"simulated, not on chain: forecast seed, nothing stored\"," + s[1:]
}

func itoa(x int) string  { return strconv.Itoa(x) }
func i64(x int64) string { return strconv.FormatInt(x, 10) }

// q quotes s as a JSON string.
func q(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"' || r == '\\':
			b.WriteByte('\\')
			b.WriteRune(r)
		case r < 0x20:
			b.WriteString("\\u00")
			b.WriteByte("0123456789abcdef"[r>>4])
			b.WriteByte("0123456789abcdef"[r&15])
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}
