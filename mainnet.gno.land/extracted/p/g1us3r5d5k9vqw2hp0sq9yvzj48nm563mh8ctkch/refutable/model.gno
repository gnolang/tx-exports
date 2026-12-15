package refutable

import (
	"strconv"
	"strings"
)

// Series is one metric over time. Stored values are real values times
// Scale (e.g. Scale 1_000_000 for micro-dollars); Decimals controls display.
type Series struct {
	Key      string
	Label    string
	Unit     string
	Scale    int64 // 0 or 1 means plain integers
	Decimals int
	Values   []int64 // Values[i] is the value after step i+1
}

// Result is the output of one deterministic simulation run.
type Result struct {
	StepName string // e.g. "month"
	Series   []Series
	Halted   int    // step at which the simulation stopped early, 0 if it ran to the end
	Note     string // optional one-line note shown with the result
}

// Steps returns the number of simulated steps (the longest series).
func (r Result) Steps() int {
	n := 0
	for _, s := range r.Series {
		if len(s.Values) > n {
			n = len(s.Values)
		}
	}
	return n
}

// Get returns the series for key, or nil if absent.
func (r Result) Get(key string) *Series {
	for i := range r.Series {
		if r.Series[i].Key == key {
			return &r.Series[i]
		}
	}
	return nil
}

// Values returns the values of the series for key (nil if absent).
func (r Result) Values(key string) []int64 {
	s := r.Get(key)
	if s == nil {
		return nil
	}
	return s.Values
}

// Verdict is the outcome of checking one claim against one result.
type Verdict struct {
	Holds  bool
	Step   int    // first step where the claim fails (0 if it holds or has no single step)
	Detail string // human explanation, e.g. "treasury empty in month 33"
}

// Claim is a statement about a model that the author asserts holds for
// every parameter set inside the declared domain.
type Claim struct {
	ID        string // short id, e.g. "C1"
	Title     string // short title
	Statement string // the full claim, in plain words
	Check     func(r Result) Verdict
}

// Model is what a paper author implements. Simulate must be deterministic:
// same Params, same Result.
type Model interface {
	Params() []ParamSpec
	Simulate(p Params) Result
	Claims() []Claim
}

// Run simulates and enforces the framework bounds on the result, so that a
// buggy or greedy model cannot blow up Render or a transaction.
func Run(m Model, p Params) Result {
	r := m.Simulate(p)
	if len(r.Series) > MaxSeries {
		panic("refutable: model returned too many series")
	}
	for _, s := range r.Series {
		if len(s.Values) > MaxSteps {
			panic("refutable: model returned more than " + strconv.Itoa(MaxSteps) + " steps")
		}
	}
	return r
}

// Evaluate runs the model and checks every claim.
func Evaluate(m Model, p Params) (Result, []Verdict) {
	r := Run(m, p)
	claims := m.Claims()
	vs := make([]Verdict, len(claims))
	for i, c := range claims {
		vs[i] = c.Check(r)
	}
	return r, vs
}

// FindClaim returns the claim with the given id (case-insensitive).
func FindClaim(m Model, id string) (Claim, bool) {
	for _, c := range m.Claims() {
		if strings.EqualFold(c.ID, strings.TrimSpace(id)) {
			return c, true
		}
	}
	return Claim{}, false
}

// MulDiv returns a*b/d with Go truncation, panicking on int64 overflow or a
// zero divisor. Use it for every fixed-point step of a model so that an
// extreme parameter set fails loudly instead of wrapping around.
func MulDiv(a, b, d int64) int64 {
	if d == 0 {
		panic("refutable: division by zero")
	}
	if a == 0 || b == 0 {
		return 0
	}
	p := a * b
	if p/b != a || (a == -1 && b == minInt64) || (b == -1 && a == minInt64) {
		panic("refutable: fixed-point overflow")
	}
	return p / d
}

const minInt64 = -1 << 63

// Clamp limits v to [lo, hi].
func Clamp(v, lo, hi int64) int64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}
