package hub

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
)

// Benchmarks: anyone posts a test set for a tag; anyone scores any model of
// that tag against it on-chain; Render shows the leaderboard. A benchmark is
// sealed before it can score, and a sealed benchmark never changes, so a
// score cannot be moved after the fact. The cases are public: a score is
// evidence on known data, not a held-out result.

const (
	MaxBenchCases      = 64
	MaxBenchPerCreator = 16
	MaxBenchModels     = 100 // runs per benchmark, finished or open (leaderboard size)
	// RunTTL: an unfinished run with no batch for this many blocks gives
	// up its slot when the benchmark is full, so abandoned runs cannot
	// block the leaderboard.
	RunTTL = int64(1000)
)

type benchmark struct {
	tag, title string
	creator    address
	inBytes    int
	classes    int
	cases      []testCase
	sealed     bool
	height     int64
}

// benchScore is one model's run against one benchmark.
type benchScore struct {
	passed, ran int
	height      int64 // when the run completed (0 while running)
	last        int64 // height of the latest batch
}

var (
	benches    avl.Tree // bench key -> *benchmark
	benchCount int
	benchBy    avl.Tree // creator address -> int (benchmarks posted)
	scores     avl.Tree // bench key + "/" + model key -> *benchScore
	scoredN    avl.Tree // bench key -> int (models scored or running)
)

func getBench(bid int) *benchmark {
	v := benches.Get(key(bid))
	if v == nil {
		panic("hub: unknown benchmark")
	}
	return v.(*benchmark)
}

// PostBenchmark creates an empty, unsealed benchmark for tag. Anyone may
// call it, up to MaxBenchPerCreator times. Panics: "hub: bad tag",
// "hub: bad title", "hub: bad input size", "hub: bad classes",
// "hub: too many benchmarks".
func PostBenchmark(cur realm, tag, title string, inBytes, classes int) int {
	noFunds(cur)
	caller := cur.Previous().Address()
	if !validTag(tag) {
		panic("hub: bad tag")
	}
	if len(title) == 0 || len(title) > MaxTitle {
		panic("hub: bad title")
	}
	if inBytes < 1 || inBytes > 512 {
		panic("hub: bad input size")
	}
	if classes < 2 || classes > 4096 {
		panic("hub: bad classes")
	}
	n := count(&benchBy, caller.String())
	if n >= MaxBenchPerCreator {
		panic("hub: too many benchmarks")
	}
	benchBy.Set(caller.String(), n+1)
	benchCount++
	bid := benchCount
	benches.Set(key(bid), &benchmark{tag: tag, title: title, creator: caller, inBytes: inBytes, classes: classes})
	chain.Emit("BenchmarkPosted", "bench", strconv.Itoa(bid), "tag", tag)
	return bid
}

// AddBenchCase adds one case to an unsealed benchmark. Only its creator may
// call it. Panics: "hub: unknown benchmark", "hub: not the creator",
// "hub: benchmark is sealed", "hub: too many cases", "hub: bad expected class",
// "hub: bad input", "hub: duplicate case".
func AddBenchCase(cur realm, bid int, inputHex string, expected int) {
	noFunds(cur)
	b := getBench(bid)
	if b.creator != cur.Previous().Address() {
		panic("hub: not the creator")
	}
	if b.sealed {
		panic("hub: benchmark is sealed")
	}
	if len(b.cases) >= MaxBenchCases {
		panic("hub: too many cases")
	}
	if expected < 0 || expected >= b.classes {
		panic("hub: bad expected class")
	}
	if len(inputHex) != 2*b.inBytes || !isHex(inputHex) {
		panic("hub: bad input")
	}
	in := strings.ToLower(inputHex)
	for _, c := range b.cases { // repeated cases would weigh one input many times
		if c.input == in {
			panic("hub: duplicate case")
		}
	}
	b.cases = append(b.cases, testCase{input: in, expected: expected})
}

func isHex(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F') {
			return false
		}
	}
	return true
}

// Seal freezes a benchmark so it can score models. Only its creator may
// call it. Panics: "hub: unknown benchmark", "hub: not the creator",
// "hub: benchmark is sealed", "hub: no cases".
func Seal(cur realm, bid int) {
	noFunds(cur)
	b := getBench(bid)
	if b.creator != cur.Previous().Address() {
		panic("hub: not the creator")
	}
	if b.sealed {
		panic("hub: benchmark is sealed")
	}
	if len(b.cases) == 0 {
		panic("hub: no cases")
	}
	b.sealed = true
	b.height = runtime.ChainHeight()
	chain.Emit("BenchmarkSealed", "bench", strconv.Itoa(bid), "cases", strconv.Itoa(len(b.cases)))
}

// Score runs the next n cases of benchmark bid through model mid and
// returns the running totals. Anyone may call it; batches keep gas bounded
// for big models. The model must carry the benchmark's tag (SetListing) and
// match its input size and class count. Panics: "hub: unknown benchmark",
// "hub: benchmark not sealed", "hub: unknown model", "hub: tag mismatch",
// "hub: shape mismatch", "hub: bad batch", "hub: already scored",
// "hub: leaderboard full" (100 runs and none stale; see RunTTL).
// Choose n so that n model evals fit in one transaction's gas.
func Score(cur realm, bid, mid, n int) (passed, ran, total int, done bool) {
	noFunds(cur)
	b := getBench(bid)
	if !b.sealed {
		panic("hub: benchmark not sealed")
	}
	e := get(mid)
	if _, tag, _, _, _, _, _ := Listing(mid); tag != b.tag {
		panic("hub: tag mismatch")
	}
	if e.model.InBytes() != b.inBytes || e.model.Classes() != b.classes {
		panic("hub: shape mismatch")
	}
	if n < 1 || n > MaxBenchCases {
		panic("hub: bad batch")
	}
	sk := key(bid) + "/" + key(mid)
	var s *benchScore
	if v := scores.Get(sk); v != nil {
		s = v.(*benchScore)
	} else {
		m := count(&scoredN, key(bid))
		if m >= MaxBenchModels && !evictStale(bid, len(b.cases)) {
			panic("hub: leaderboard full")
		} else if m < MaxBenchModels {
			scoredN.Set(key(bid), m+1)
		}
		s = &benchScore{}
		scores.Set(sk, s)
	}
	total = len(b.cases)
	if s.ran >= total {
		panic("hub: already scored")
	}
	s.last = runtime.ChainHeight()
	for i := s.ran; i < s.ran+n && i < total; i++ {
		if _, c := e.model.EvalHex(b.cases[i].input); c == b.cases[i].expected {
			s.passed++
		}
	}
	s.ran += n
	if s.ran > total {
		s.ran = total
	}
	done = s.ran == total
	if done {
		s.height = runtime.ChainHeight()
		chain.Emit("BenchmarkScored", "bench", strconv.Itoa(bid), "model", strconv.Itoa(mid),
			"passed", strconv.Itoa(s.passed), "total", strconv.Itoa(total))
	}
	return s.passed, s.ran, total, done
}

// evictStale removes the unfinished run of benchmark bid whose latest batch
// is the oldest, if that batch is more than RunTTL blocks old. It reports
// whether it freed a slot (the slot count stays the same: the new run takes it).
func evictStale(bid, total int) bool {
	cutoff := runtime.ChainHeight() - RunTTL
	oldK, oldH := "", int64(0)
	scores.Iterate(key(bid)+"/", key(bid)+"0", func(k string, v any) bool {
		s := v.(*benchScore)
		if s.ran < total && s.last < cutoff && (oldK == "" || s.last < oldH) {
			oldK, oldH = k, s.last
		}
		return false
	})
	if oldK == "" {
		return false
	}
	scores.Remove(oldK)
	chain.Emit("BenchmarkRunEvicted", "bench", strconv.Itoa(bid), "model", strings.TrimLeft(oldK[len(key(bid))+1:], "0"))
	return true
}

// Benchmark returns benchmark bid. Panics: "hub: unknown benchmark".
func Benchmark(bid int) (tag, title, creator string, inBytes, classes, cases int, sealed bool) {
	b := getBench(bid)
	return b.tag, b.title, b.creator.String(), b.inBytes, b.classes, len(b.cases), b.sealed
}

// BenchCase returns case i of benchmark bid (the cases are public).
func BenchCase(bid, i int) (inputHex string, expected int) {
	b := getBench(bid)
	if i < 0 || i >= len(b.cases) {
		panic("hub: unknown case")
	}
	return b.cases[i].input, b.cases[i].expected
}

// BenchScore returns model mid's run on benchmark bid (zeros if never run).
func BenchScore(bid, mid int) (passed, ran, total int, done bool) {
	b := getBench(bid)
	v := scores.Get(key(bid) + "/" + key(mid))
	if v == nil {
		return 0, 0, len(b.cases), false
	}
	s := v.(*benchScore)
	return s.passed, s.ran, len(b.cases), s.ran == len(b.cases)
}

// benchRow is one finished run in Leaderboard. It is declared at package level:
// the chain's package check refuses values of a function-local type that leave the function.
type benchRow struct {
	id     int
	passed int
	height int64
}

// Leaderboard returns up to limit model IDs with a finished run on bid,
// best first: more cases passed, then the earlier finish, then the lower ID.
func Leaderboard(bid, limit int) []int {
	b := getBench(bid)
	if limit < 1 || limit > MaxBenchModels {
		panic("hub: bad page")
	}
	var rows []benchRow
	p := key(bid) + "/"
	scores.Iterate(p, key(bid)+"0", func(k string, v any) bool {
		s := v.(*benchScore)
		if s.ran == len(b.cases) {
			id, _ := strconv.Atoi(k[len(p):])
			rows = append(rows, benchRow{id, s.passed, s.height})
		}
		return false
	})
	better := func(a, c benchRow) bool {
		if a.passed != c.passed {
			return a.passed > c.passed
		}
		if a.height != c.height {
			return a.height < c.height
		}
		return a.id < c.id
	}
	for i := 1; i < len(rows); i++ { // insertion sort, at most MaxBenchModels rows
		for j := i; j > 0 && better(rows[j], rows[j-1]); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	var out []int
	for i := 0; i < len(rows) && i < limit; i++ {
		out = append(out, rows[i].id)
	}
	return out
}

func benchLink(bid int) string {
	return "[" + strconv.Itoa(bid) + "](" + strings.TrimPrefix(selfPath, "gno.land") + ":bench/" + strconv.Itoa(bid) + ")"
}

func renderBenchList(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# Benchmarks\n\nAnyone posts a test set for a tag (`PostBenchmark`, `AddBenchCase`, `Seal`); anyone scores a model of that tag against it (`Score`, in batches).\n\n")
	b.WriteString("| ID | Title | Tag | Cases | Sealed | Runs (open or finished) |\n|---|---|---|---|---|---|\n")
	benches.ReverseIterateByOffset(0, renderLimit, func(k string, v any) bool {
		bid, _ := strconv.Atoi(k)
		x := v.(*benchmark)
		sealed := "no"
		if x.sealed {
			sealed = "yes"
		}
		b.WriteString("| " + benchLink(bid) + " | " + sanitize.TableCell(x.title) + " | " + x.tag + " | " +
			strconv.Itoa(len(x.cases)) + " | " + sealed + " | " + strconv.Itoa(count(&scoredN, k)) + " |\n")
		return false
	})
	b.WriteString("\n" + strconv.Itoa(benches.Size()) + " benchmark(s).\n")
	res.Write(b.String())
}

func renderBench(res *mux.ResponseWriter, req *mux.Request) {
	bid, err := strconv.Atoi(req.GetVar("id"))
	if err != nil || strconv.Itoa(bid) != req.GetVar("id") || !benches.Has(key(bid)) {
		res.Write("# Benchmark not found\n")
		return
	}
	x := getBench(bid)
	var b strings.Builder
	b.WriteString("# Benchmark " + strconv.Itoa(bid) + ": " + sanitize.InlineText(x.title) + "\n\n")
	b.WriteString("Tag `" + x.tag + "`, " + strconv.Itoa(len(x.cases)) + " public case(s), input " + strconv.Itoa(x.inBytes) +
		" bytes, " + strconv.Itoa(x.classes) + " classes, posted by " + x.creator.String() + ".")
	if !x.sealed {
		b.WriteString(" Not sealed yet: it cannot score models.\n")
		res.Write(b.String())
		return
	}
	b.WriteString(" Sealed at height " + strconv.FormatInt(x.height, 10) + ".\n\n## Leaderboard\n\n")
	b.WriteString("| Rank | Model | Passed | Accuracy | Finished at height |\n|---|---|---|---|---|\n")
	for i, mid := range Leaderboard(bid, MaxBenchModels) {
		p, _, tot, _ := BenchScore(bid, mid)
		s := scores.Get(key(bid) + "/" + key(mid)).(*benchScore)
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + link(mid) + " | " + strconv.Itoa(p) + "/" + strconv.Itoa(tot) +
			" | " + strconv.Itoa(p*100/tot) + "% | " + strconv.FormatInt(s.height, 10) + " |\n")
	}
	res.Write(b.String())
}
