package proofmark

import (
	"errors"
	"strconv"
	"strings"
)

// Config controls a run. The zero value is usable: every field has a default.
type Config struct {
	// Runs is how many generated cases to try. Default 100.
	Runs int
	// Seed starts the random sequence. Default 1. A report prints the seed, and
	// running again with it reproduces the same cases.
	Seed uint64
	// MaxSize is the size passed to generators on the last case; sizes grow
	// evenly from 0 up to it. Default 30.
	MaxSize int
	// MaxShrinks bounds how many candidates the shrinker may try after a
	// failure. Default 500.
	MaxShrinks int
}

func (c Config) withDefaults() Config {
	if c.Runs <= 0 {
		c.Runs = 100
	}
	if c.Seed == 0 {
		c.Seed = 1
	}
	if c.MaxSize <= 0 {
		c.MaxSize = 30
	}
	if c.MaxShrinks <= 0 {
		c.MaxShrinks = 500
	}
	return c
}

// sizeFor spreads sizes evenly over a run: case 0 gets 0, the last gets MaxSize.
func (c Config) sizeFor(run int) int {
	if c.Runs <= 1 {
		return c.MaxSize
	}
	return run * c.MaxSize / (c.Runs - 1)
}

// Property is the statement under test. It receives one value per generator,
// in order, and returns nil when the statement holds for them. A panic inside
// a property counts as a failure and is reported with its message.
type Property func(args []any) error

// Result describes a finished run.
type Result struct {
	// OK is true when every case passed.
	OK bool
	// Runs is the number of cases tried, including the failing one.
	Runs int
	// Seed is the seed the run used.
	Seed uint64
	// Args is the smallest failing input found; nil when OK.
	Args []any
	// Original is the failing input as first generated, before shrinking.
	Original []any
	// Failure is the error the property returned for Args.
	Failure string
	// Shrinks counts the simplifications that kept the property failing.
	Shrinks int
	// Tries counts every candidate the shrinker ran.
	Tries int

	gens []Gen
}

// Check runs prop against generated inputs and, on the first failure, shrinks
// the input to the simplest one it can find that still fails.
func Check(cfg Config, gens []Gen, prop Property) Result {
	cfg = cfg.withDefaults()
	rnd := NewRand(cfg.Seed)
	for run := 0; run < cfg.Runs; run++ {
		size := cfg.sizeFor(run)
		args := make([]any, len(gens))
		for i, g := range gens {
			args[i] = g.Generate(rnd, size)
		}
		err := runProperty(prop, args)
		if err == nil {
			continue
		}
		res := Result{Runs: run + 1, Seed: cfg.Seed, Original: cloneSlice(args), gens: gens}
		res.Args, res.Failure, res.Shrinks, res.Tries = shrinkArgs(cfg, gens, prop, args, err)
		return res
	}
	return Result{OK: true, Runs: cfg.Runs, Seed: cfg.Seed, gens: gens}
}

// runProperty calls prop and turns a panic into an error.
func runProperty(prop Property, args []any) (err error) {
	defer func() {
		if r := recover(); r != nil {
			err = errors.New("panic: " + panicText(r))
		}
	}()
	return prop(args)
}

func panicText(r any) string {
	switch x := r.(type) {
	case string:
		return x
	case error:
		return x.Error()
	}
	return "non-text panic value"
}

// shrinkArgs repeatedly replaces one argument with a simpler candidate, keeping
// each replacement that still fails, until no candidate fails or the budget is spent.
func shrinkArgs(cfg Config, gens []Gen, prop Property, args []any, first error) ([]any, string, int, int) {
	best := cloneSlice(args)
	failure := first.Error()
	shrinks, tries := 0, 0
	improved := true
	for improved && tries < cfg.MaxShrinks {
		improved = false
		for i := range gens {
			for _, c := range gens[i].Shrink(best[i]) {
				if tries >= cfg.MaxShrinks {
					break
				}
				tries++
				trial := cloneSlice(best)
				trial[i] = c
				if err := runProperty(prop, trial); err != nil {
					best = trial
					failure = err.Error()
					shrinks++
					improved = true
					break
				}
			}
		}
	}
	return best, failure, shrinks, tries
}

// FormatArgs prints args the way the run's generators print them.
func (r Result) FormatArgs(args []any) string {
	parts := make([]string, len(args))
	for i, a := range args {
		if i < len(r.gens) {
			parts[i] = r.gens[i].Format(a)
		} else {
			parts[i] = FormatValue(a)
		}
	}
	return "(" + strings.Join(parts, ", ") + ")"
}

// Report is a readable account of the run, for logs and failure messages.
func (r Result) Report() string {
	if r.OK {
		return "passed " + strconv.Itoa(r.Runs) + " cases (seed " + strconv.FormatUint(r.Seed, 10) + ")"
	}
	var b strings.Builder
	b.WriteString("property failed on case " + strconv.Itoa(r.Runs) + " (seed " + strconv.FormatUint(r.Seed, 10) + ")\n")
	b.WriteString("  counterexample: " + r.FormatArgs(r.Args) + "\n")
	b.WriteString("  failure:        " + r.Failure + "\n")
	if r.Shrinks > 0 {
		b.WriteString("  shrunk " + strconv.Itoa(r.Shrinks) + " times from " + r.FormatArgs(r.Original) + "\n")
	}
	return b.String()
}

// TB is the part of *testing.T that proofmark uses. Accepting it as an
// interface keeps this package free of the testing import, so the same code
// runs in tests and inside a realm.
type TB interface {
	Fatalf(format string, args ...any)
}

// ForAll runs Check and fails the test with the report when the property does
// not hold.
func ForAll(t TB, cfg Config, gens []Gen, prop Property) {
	res := Check(cfg, gens, prop)
	if !res.OK {
		t.Fatalf("%s", res.Report())
	}
}
