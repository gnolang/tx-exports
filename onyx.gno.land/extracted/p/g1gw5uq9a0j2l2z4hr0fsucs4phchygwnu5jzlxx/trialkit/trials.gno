package trialkit

import (
	"strconv"
	"strings"
)

// Failure is the first test case a submission got wrong.
type Failure struct {
	Input string
	Want  string
	Got   string
}

// Report is the result of grading one submission.
type Report struct {
	Trial  string
	Cases  int // cases run
	Passed int // cases passed before the first failure
	Fail   *Failure
}

// OK reports whether every case passed.
func (r Report) OK() bool { return r.Fail == nil && r.Cases > 0 && r.Passed == r.Cases }

// Summary is a one-line human verdict.
func (r Report) Summary() string {
	if r.OK() {
		return "PASS " + r.Trial + " (" + strconv.Itoa(r.Cases) + "/" + strconv.Itoa(r.Cases) + " cases)"
	}
	s := "FAIL " + r.Trial + " (" + strconv.Itoa(r.Passed) + "/" + strconv.Itoa(r.Cases) + " cases)"
	if r.Fail != nil {
		s += ": input " + r.Fail.Input + ", want " + r.Fail.Want + ", got " + r.Fail.Got
	}
	return s
}

type grader struct {
	rep Report
}

func newGrader(trial string, cases int) *grader {
	return &grader{rep: Report{Trial: trial, Cases: cases}}
}

// check records one case; returns false once a case has failed.
func (g *grader) check(input, want, got string) bool {
	if g.rep.Fail != nil {
		return false
	}
	if want != got {
		g.rep.Fail = &Failure{Input: Clip(input), Want: Clip(Quote(want)), Got: Clip(Quote(got))}
		return false
	}
	g.rep.Passed++
	return true
}

// Quote wraps s in double quotes (no escaping beyond newlines).
func Quote(s string) string {
	return "\"" + strings.ReplaceAll(s, "\n", "\\n") + "\""
}

// Clip shortens s to at most 80 bytes on a rune boundary.
func Clip(s string) string {
	const max = 80
	if len(s) <= max {
		return s
	}
	cut := max
	for cut > 0 && (s[cut]&0xC0) == 0x80 {
		cut--
	}
	return s[:cut] + "…"
}

var names = []string{
	"Ada", "Brann", "Cleo", "Dagny", "Elrik", "Fen", "Gimra", "Hollis", "Ines", "Jae",
	"Kesh", "Lumi", "Marek", "Nyx", "Oona", "Pip", "Quill", "Rosa", "Sven", "Tamsin",
	"Ulla", "Vex", "Wren", "Xiomara", "Yori", "Zed", "Ñuño", "Søren", "Zoë", "Mía",
}

var words = []string{
	"ale", "mead", "gnome", "tavern", "realm", "coin", "quest", "stool", "barrel", "song",
	"ember", "hearth", "rune", "forge", "lantern", "map", "dice", "bard", "keg", "oak",
}

// ---- Trial 1: greet ----

// WantGreet is the reference answer for the greet trial.
func WantGreet(name string) string { return "Hello, " + name + "!" }

// CheckGreet grades fn(name) == "Hello, <name>!".
func CheckGreet(fn func(string) string, seed uint64) Report {
	r := NewRand(seed)
	g := newGrader("greet", 5)
	for i := 0; i < 5; i++ {
		n := r.Pick(names)
		if !g.check(Quote(n), WantGreet(n), fn(n)) {
			break
		}
	}
	return g.rep
}

// ---- Trial 2: fizzbuzz ----

// WantFizzBuzz is the reference answer.
func WantFizzBuzz(n int) string {
	switch {
	case n%15 == 0:
		return "FizzBuzz"
	case n%3 == 0:
		return "Fizz"
	case n%5 == 0:
		return "Buzz"
	}
	return strconv.Itoa(n)
}

// CheckFizzBuzz grades the classic: multiples of 3 -> Fizz, of 5 -> Buzz,
// of both -> FizzBuzz, else the number.
func CheckFizzBuzz(fn func(int) string, seed uint64) Report {
	r := NewRand(seed)
	const cases = 24
	g := newGrader("fizzbuzz", cases)
	for i := 0; i < cases; i++ {
		n := 1 + r.Intn(100000)
		switch i % 4 { // force every branch to appear
		case 0:
			n = n - n%15 + 15
		case 1:
			n = n - n%3 + 3
			if n%5 == 0 {
				n += 3
			}
		case 2:
			n = n - n%5 + 5
			if n%3 == 0 {
				n += 5
			}
		}
		if !g.check(strconv.Itoa(n), WantFizzBuzz(n), fn(n)) {
			break
		}
	}
	return g.rep
}

// ---- Trial 3: reverse ----

// WantReverse reverses by runes (so "Zoë 世界" survives).
func WantReverse(s string) string {
	rs := []rune(s)
	for i, j := 0, len(rs)-1; i < j; i, j = i+1, j-1 {
		rs[i], rs[j] = rs[j], rs[i]
	}
	return string(rs)
}

var fixedReverse = []string{"", "a", "¡Hola, 世界!", "Zoë"}

// CheckReverse grades rune-aware string reversal.
func CheckReverse(fn func(string) string, seed uint64) Report {
	r := NewRand(seed)
	inputs := append([]string{}, fixedReverse...)
	for i := 0; i < 4; i++ {
		inputs = append(inputs, r.Pick(names)+" "+r.Pick(words)+" "+r.Pick(names))
	}
	// shuffle so the fixed cases are not always first
	for i := len(inputs) - 1; i > 0; i-- {
		j := r.Intn(i + 1)
		inputs[i], inputs[j] = inputs[j], inputs[i]
	}
	g := newGrader("reverse", len(inputs))
	for _, in := range inputs {
		if !g.check(Quote(in), WantReverse(in), fn(in)) {
			break
		}
	}
	return g.rep
}

// ---- Trial 4: primes ----

// WantPrimes lists the primes below n (sieve of Eratosthenes).
func WantPrimes(n int) []int {
	if n < 3 {
		return []int{}
	}
	comp := make([]bool, n)
	out := []int{}
	for i := 2; i < n; i++ {
		if comp[i] {
			continue
		}
		out = append(out, i)
		for j := i * i; j < n; j += i {
			comp[j] = true
		}
	}
	return out
}

// JoinInts renders xs as "[2 3 5]".
func JoinInts(xs []int) string {
	var b strings.Builder
	b.WriteString("[")
	for i, x := range xs {
		if i > 0 {
			b.WriteString(" ")
		}
		b.WriteString(strconv.Itoa(x))
	}
	b.WriteString("]")
	return b.String()
}

// CheckPrimes grades fn(n) == every prime p with 2 <= p < n, ascending.
func CheckPrimes(fn func(int) []int, seed uint64) Report {
	r := NewRand(seed)
	ns := []int{2, 3 + r.Intn(40), 100 + r.Intn(900)}
	g := newGrader("primes", len(ns))
	for _, n := range ns {
		got := fn(n)
		if got == nil {
			got = []int{}
		}
		if !g.check(strconv.Itoa(n), JoinInts(WantPrimes(n)), JoinInts(got)) {
			break
		}
	}
	return g.rep
}

// ---- Trial 5: tally ----

// WantTally counts space-separated words and returns "word:count" pairs,
// most frequent first, ties broken alphabetically, joined by commas.
func WantTally(text string) string {
	counts := map[string]int{}
	keys := []string{}
	for _, w := range strings.Fields(text) {
		if counts[w] == 0 {
			keys = append(keys, w)
		}
		counts[w]++
	}
	// insertion sort: count desc, then word asc
	for i := 1; i < len(keys); i++ {
		for j := i; j > 0 && tallyLess(counts, keys[j], keys[j-1]); j-- {
			keys[j], keys[j-1] = keys[j-1], keys[j]
		}
	}
	parts := make([]string, len(keys))
	for i, k := range keys {
		parts[i] = k + ":" + strconv.Itoa(counts[k])
	}
	return strings.Join(parts, ",")
}

func tallyLess(c map[string]int, a, b string) bool {
	if c[a] != c[b] {
		return c[a] > c[b]
	}
	return a < b
}

// CheckTally grades word-frequency tallies.
func CheckTally(fn func(string) string, seed uint64) Report {
	r := NewRand(seed)
	inputs := []string{"", "  ale   ale mead  "}
	for i := 0; i < 3; i++ {
		n := 4 + r.Intn(10)
		ws := make([]string, n)
		for k := range ws {
			ws[k] = words[r.Intn(6)] // small vocabulary => repeats and ties
		}
		inputs = append(inputs, strings.Join(ws, " "))
	}
	g := newGrader("tally", len(inputs))
	for _, in := range inputs {
		if !g.check(Quote(in), WantTally(in), fn(in)) {
			break
		}
	}
	return g.rep
}

// ---- Trial 6: counter (state) ----

// CheckCounter grades a persistent counter: inc() adds one and returns the
// new value, get() returns the current value. State lives in the
// submitter's own realm and must survive between submissions.
func CheckCounter(inc func() int, get func() int, seed uint64) Report {
	r := NewRand(seed)
	k := 3 + r.Intn(5)
	g := newGrader("counter", k+1)
	start := get()
	for i := 1; i <= k; i++ {
		if !g.check("inc() #"+strconv.Itoa(i)+" from "+strconv.Itoa(start), strconv.Itoa(start+i), strconv.Itoa(inc())) {
			return g.rep
		}
	}
	g.check("get() after "+strconv.Itoa(k)+" incs", strconv.Itoa(start+k), strconv.Itoa(get()))
	return g.rep
}

// ---- Trial 7: ledger (state machine) ----

// LedgerStart is the balance every never-seen account starts with.
const LedgerStart = 100

// CheckLedger grades a tiny bank: every new account starts with 100 coins;
// transfer(from, to, amount) moves coins and returns true only when
// amount > 0, from != to and from has enough; otherwise it changes nothing
// and returns false. balance(who) returns the current balance.
func CheckLedger(transfer func(from, to string, amount int) bool, balance func(who string) int, seed uint64) Report {
	r := NewRand(seed)
	// fresh account names per run so earlier submissions do not interfere
	tag := strconv.FormatUint(r.Next()%1000000007, 36)
	accts := []string{"ada-" + tag, "bo-" + tag, "cy-" + tag, "di-" + tag}
	model := map[string]int{}
	bal := func(a string) int {
		v, ok := model[a]
		if !ok {
			return LedgerStart
		}
		return v
	}
	const ops = 20
	g := newGrader("ledger", ops+len(accts))
	for i := 0; i < ops; i++ {
		from := accts[r.Intn(len(accts))]
		to := accts[r.Intn(len(accts))]
		amt := r.Intn(90) - 10 // includes zero/negative amounts
		if i%5 == 4 {
			amt = bal(from) + 1 + r.Intn(20) // force overdrafts
		}
		want := amt > 0 && from != to && bal(from) >= amt
		if want {
			model[from] = bal(from) - amt
			model[to] = bal(to) + amt
		}
		in := "transfer(" + from + ", " + to + ", " + strconv.Itoa(amt) + ")"
		if !g.check(in, strconv.FormatBool(want), strconv.FormatBool(transfer(from, to, amt))) {
			return g.rep
		}
	}
	for _, a := range accts {
		if !g.check("balance("+a+")", strconv.Itoa(bal(a)), strconv.Itoa(balance(a))) {
			return g.rep
		}
	}
	return g.rep
}
