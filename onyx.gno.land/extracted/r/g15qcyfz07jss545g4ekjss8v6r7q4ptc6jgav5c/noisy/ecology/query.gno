package ecology

import (
	"strconv"
	"strings"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator"
	ecoleague "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league"
)

// ForecastBudget bounds a Forecast: generations * n * n <= ForecastBudget,
// so a vm/qeval call stays well inside the query gas limit.
const ForecastBudget = 300000

// StateJSON returns the population as it stands: one object per program in
// the order they entered, shares as decimal fractions of the population.
func StateJSON() string {
	var b strings.Builder
	b.WriteString("{\"gen\":" + itoa(gen) + ",\"target\":" + itoa(target) + ",\"left\":" + itoa(target-gen))
	b.WriteString(",\"started\":" + strconv.FormatBool(len(progs) > 0) + ",\"plays\":" + itoa(plays))
	b.WriteString(",\"foundingGens\":" + itoa(FoundingGens) + ",\"runGens\":" + itoa(RunGens) + ",\"every\":" + itoa(Every))
	b.WriteString(",\"entryShare\":" + replicator.Fixed(EntryShare, 6) + ",\"extinctBelow\":" + replicator.Fixed(ExtinctBelow, 6))
	b.WriteString(",\"budget\":" + itoa(Budget) + ",\"maxGensPerPlay\":" + itoa(maxGens()))
	b.WriteString(",\"leagueDone\":" + itoa(ecoleague.Done()) + ",\"leagueSize\":" + itoa(ecoleague.Size()))
	b.WriteString(",\"programs\":[")
	for k := range progs {
		if k > 0 {
			b.WriteString(",")
		}
		b.WriteString(progJSON(k))
	}
	b.WriteString("]}")
	return b.String()
}

func maxGens() int {
	n := len(progs)
	if n == 0 {
		return 0
	}
	if m := Budget / (n * n); m > 0 {
		return m
	}
	return 1
}

// progJSON is one program: k is its index in the population.
func progJSON(k int) string {
	p := progs[k]
	tk := ""
	if p.Taker >= 0 {
		tk = progs[p.Taker].ID
	}
	return "{\"k\":" + itoa(k) + ",\"league\":" + itoa(p.L) + ",\"id\":" + q(p.ID) + ",\"name\":" + q(p.Name) +
		",\"author\":" + q(p.Author) + ",\"legend\":" + itoa(p.Legend) + ",\"ours\":" + strconv.FormatBool(ours(p)) +
		",\"startGen\":" + itoa(p.StartGen) + ",\"startShare\":" + replicator.Fixed(p.StartShare, 9) +
		",\"share\":" + replicator.Fixed(shares[k], 9) + ",\"shareExact\":" + strconv.FormatUint(shares[k], 10) +
		",\"peak\":" + replicator.Fixed(p.Peak, 9) + ",\"peakGen\":" + itoa(p.PeakGen) +
		",\"extinctGen\":" + itoa(p.Below) + ",\"taker\":" + q(tk) + ",\"benchedGen\":" + itoa(p.BenchedGen) +
		",\"enteredHeight\":" + i64(p.Height) + "}"
}

// ProgJSON returns one program (by league id) and its recorded curve:
// [generation, share in 1/65535 of the population] every Every generations,
// from its entry on.
func ProgJSON(id string) string {
	k := find(id)
	var b strings.Builder
	b.WriteString("{\"program\":" + progJSON(k) + ",\"unit\":65535,\"curve\":[")
	from := firstRec(progs[k].StartGen)
	for i := from; i < nrec(); i++ {
		c, g, _ := recAt(i)
		if i > from {
			b.WriteString(",")
		}
		b.WriteString("[" + itoa(g) + "," + strconv.FormatUint(valAt(c, k), 10) + "]")
	}
	b.WriteString("]}")
	return b.String()
}

// HistoryJSON returns the recorded generations, every stride-th record
// (stride >= 1, and always the last): the ids in population order, then
// rows [generation, s_0, s_1, ...] with shares in 1/65535 of the population
// (0 before a program entered).
func HistoryJSON(stride int) string {
	if stride < 1 {
		stride = 1
	}
	var b strings.Builder
	b.WriteString("{\"unit\":65535,\"every\":" + itoa(Every) + ",\"stride\":" + itoa(stride) + ",\"ids\":[")
	for k, p := range progs {
		if k > 0 {
			b.WriteString(",")
		}
		b.WriteString(q(p.ID))
	}
	b.WriteString("],\"names\":[")
	for k, p := range progs {
		if k > 0 {
			b.WriteString(",")
		}
		b.WriteString(q(p.Name))
	}
	b.WriteString("],\"rows\":[")
	nr := nrec()
	first := true
	for i := 0; i < nr; i++ {
		if i%stride != 0 && i != nr-1 {
			continue
		}
		if !first {
			b.WriteString(",")
		}
		first = false
		c, g, _ := recAt(i)
		b.WriteString("[" + itoa(g))
		for k := range progs {
			b.WriteString("," + strconv.FormatUint(valAt(c, k), 10))
		}
		b.WriteString("]")
	}
	b.WriteString("]}")
	return b.String()
}

// MatrixJSON returns the payoff matrix the population runs on, exactly:
// pay[i][j] is program i's points per move against j, in units of
// 1/PayOne (replicator.PerMove of the league's points and moves).
func MatrixJSON() string {
	pay := matrix()
	var b strings.Builder
	b.WriteString("{\"payOne\":" + strconv.FormatUint(replicator.PayOne, 10) + ",\"ids\":[")
	for k, p := range progs {
		if k > 0 {
			b.WriteString(",")
		}
		b.WriteString(q(p.ID))
	}
	b.WriteString("],\"pay\":[")
	for i, row := range pay {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("[")
		for j, x := range row {
			if j > 0 {
				b.WriteString(",")
			}
			b.WriteString(strconv.FormatUint(x, 10))
		}
		b.WriteString("]")
	}
	b.WriteString("]}")
	return b.String()
}

// FoundingJSON returns the founding run's exact shares at generation
// FoundingGens, in units of 1/One (One = 2^40), with the 15 ids; "done" is
// false until the run gets there.
func FoundingJSON() string {
	var b strings.Builder
	b.WriteString("{\"one\":" + strconv.FormatUint(replicator.One, 10) + ",\"gens\":" + itoa(FoundingGens) + ",\"done\":" + strconv.FormatBool(founding != nil) + ",\"ids\":[")
	for k := 0; k < len(progs) && k < Founding; k++ {
		if k > 0 {
			b.WriteString(",")
		}
		b.WriteString(q(progs[k].ID))
	}
	b.WriteString("],\"shares\":[")
	for k, s := range founding {
		if k > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.FormatUint(s, 10))
	}
	b.WriteString("]}")
	return b.String()
}

// Forecast simulates the entry of the program at path into the population
// as it stands now, and stores nothing (free with vm/qeval). Its matches
// come from the league's Forecast (a forecast seed, not the seed the league
// will draw), it enters at EntryShare, and the population runs gens
// generations (RunGens if gens <= 0; fewer if ForecastBudget is reached).
// It returns every program's curve, every Every generations, as HistoryJSON
// does, with the newcomer last, and the newcomer's peak, extinction and taker
// by the same rules as Play.
func Forecast(path string, gens int) string {
	if len(progs) == 0 {
		panic("the population has not started yet")
	}
	t := ecoleague.Forecast(path)
	n := len(progs)
	for k, p := range progs {
		if p.ID == path {
			panic(path + " is already in the population, as program " + itoa(k))
		}
	}
	pay := matrix()
	for i := range pay {
		pay[i] = append(pay[i], 0)
	}
	pay = append(pay, make([]uint64, n+1))
	for x, j := range t.Opp {
		for k, p := range progs {
			if p.L == j && p.BenchedGen < 0 {
				pay[n][k] = replicator.PerMove(t.Mine[x], int64(t.Moves[x]))
				pay[k][n] = replicator.PerMove(t.Theirs[x], int64(t.Moves[x]))
			}
		}
	}
	pay[n][n] = replicator.PerMove(t.Self, int64(t.SelfMoves))
	s := replicator.Admit(shares, EntryShare)
	if gens <= 0 {
		gens = RunGens
	}
	capped := false
	if lim := ForecastBudget / ((n + 1) * (n + 1)); gens > lim {
		gens, capped = lim, true
	}
	peak, peakGen, below := s[n], 0, -1
	peakAt := append([]uint64{}, s...)
	var rows []string
	rows = append(rows, rowOf(0, s))
	for g := 1; g <= gens; g++ {
		replicator.Step(s, pay)
		if s[n] > peak {
			peak, peakGen = s[n], g
			copy(peakAt, s)
		}
		if s[n] < ExtinctBelow {
			if below < 0 {
				below = g
			}
		} else {
			below = -1
		}
		if g%Every == 0 || g == gens {
			rows = append(rows, rowOf(g, s))
		}
	}
	tk := ""
	if below >= 0 {
		var best uint64
		for j := 0; j < n; j++ {
			if s[j] > peakAt[j] && s[j]-peakAt[j] > best {
				best, tk = s[j]-peakAt[j], progs[j].ID
			}
		}
	}
	var b strings.Builder
	b.WriteString("{\"forecast\":true,\"note\":\"simulated, not on chain: forecast seed, nothing stored\",\"id\":" + q(path) + ",\"name\":" + q(t.Name) + ",\"source\":" + q(t.Source))
	b.WriteString(",\"fromGen\":" + itoa(gen) + ",\"gens\":" + itoa(gens) + ",\"capped\":" + strconv.FormatBool(capped) + ",\"entryShare\":" + replicator.Fixed(EntryShare, 6))
	b.WriteString(",\"share\":" + replicator.Fixed(s[n], 9) + ",\"peak\":" + replicator.Fixed(peak, 9) + ",\"peakGen\":" + itoa(peakGen) + ",\"extinctGen\":" + itoa(below) + ",\"taker\":" + q(tk))
	b.WriteString(",\"matches\":[")
	for x, j := range t.Opp {
		if x > 0 {
			b.WriteString(",")
		}
		b.WriteString("{\"id\":" + q(ecoleague.Get(j).ID) + ",\"mine\":" + i64(t.Mine[x]) + ",\"theirs\":" + i64(t.Theirs[x]) + ",\"moves\":" + itoa(t.Moves[x]) + "}")
	}
	b.WriteString("],\"self\":" + i64(t.Self) + ",\"selfMoves\":" + itoa(t.SelfMoves) + ",\"unit\":65535,\"ids\":[")
	for _, p := range progs {
		b.WriteString(q(p.ID) + ",")
	}
	b.WriteString(q(path) + "],\"rows\":[" + strings.Join(rows, ",") + "]}")
	return b.String()
}

func rowOf(g int, s []uint64) string {
	out := "[" + itoa(g)
	for _, x := range s {
		out += "," + strconv.FormatUint(q16(x), 10)
	}
	return out + "]"
}

// find returns the population index of the program with league id id.
func find(id string) int {
	for k, p := range progs {
		if p.ID == id {
			return k
		}
	}
	panic("not in the population: " + id)
}

func itoa(x int) string   { return strconv.Itoa(x) }
func i64(x int64) string  { return strconv.FormatInt(x, 10) }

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
