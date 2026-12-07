package brine

import (
	"chain"
	"errors"
	"strconv"
	"strings"
)

// Prop is the property under test. It receives one value per Gen and returns
// nil when the property holds, or an error describing the violation. A panic
// also counts as a violation.
type Prop func(args []any) error

// Config tunes a run. The zero value is valid.
type Config struct {
	Seed       uint64 // starting seed; run i uses Seed+i, so any failure replays alone
	Runs       int    // number of cases (default 100)
	MaxSize    int    // largest "size" handed to generators (default 30)
	MaxShrinks int    // cap on shrink attempts (default 5000)
	Size       int    // if > 0, every case uses this size (set by replay lines)
}

// Result is the outcome of Check.
type Result struct {
	Passed   bool
	Runs     int    // cases executed
	Seed     uint64 // seed of the failing case
	Size     int    // size of the failing case; Config{Seed, Size, Runs: 1} replays it
	Original []any  // first failing input
	Shrunk   []any  // minimal failing input found
	Steps    int    // successful shrink steps
	Trace    [][]any // input after each successful shrink step, in order; the last is Shrunk
	Tried    int    // shrink candidates tried
	Err      string // violation message for Shrunk
}

// Check runs prop against random inputs from gens. On the first failure it
// shrinks the input to a minimal counterexample. It is fully deterministic:
// same Config, same Result.
func Check(gens []Gen, prop Prop, cfg Config) Result {
	if cfg.Runs <= 0 {
		cfg.Runs = 100
	}
	if cfg.MaxSize <= 0 {
		cfg.MaxSize = 30
	}
	if cfg.MaxShrinks <= 0 {
		cfg.MaxShrinks = 5000
	}
	for i := 0; i < cfg.Runs; i++ {
		seed := cfg.Seed + uint64(i)
		r := NewRand(seed)
		size := 1 + i*cfg.MaxSize/cfg.Runs
		if cfg.Size > 0 {
			size = cfg.Size
		}
		args := make([]any, len(gens))
		for j, g := range gens {
			args[j] = g.Make(r, size)
		}
		if err := safeCall(prop, args); err != nil {
			res := Result{Runs: i + 1, Seed: seed, Size: size, Original: args}
			res.Shrunk, res.Err = shrink(gens, prop, args, err.Error(), cfg.MaxShrinks, &res)
			return res
		}
	}
	return Result{Passed: true, Runs: cfg.Runs}
}

func safeCall(prop Prop, args []any) (err error) {
	defer func() {
		if rec := recover(); rec != nil {
			err = errors.New("panic: " + Show(rec))
		}
	}()
	return prop(args)
}

// shrink replaces one argument at a time by a simpler one while the property
// keeps failing, visiting the arguments round-robin so none starves the
// others, until a full cycle finds nothing (a local minimum).
func shrink(gens []Gen, prop Prop, args []any, msg string, budget int, res *Result) ([]any, string) {
	best := clone(args)
	idle := 0 // consecutive args with no progress
	for i := 0; idle < len(gens); i = (i + 1) % len(gens) {
		g := gens[i]
		found := false
		if g.Shrink != nil {
			for _, cand := range g.Shrink(best[i]) {
				if res.Tried >= budget {
					return best, msg
				}
				res.Tried++
				next := clone(best)
				next[i] = cand
				if err := safeCall(prop, next); err != nil {
					best, msg = next, err.Error()
					res.Steps++
					res.Trace = append(res.Trace, next)
					found = true
					break
				}
			}
		}
		if found {
			idle = 0
		} else {
			idle++
		}
	}
	return best, msg
}

// Report renders the result as plain text for logs and test output.
func (r Result) Report() string {
	if r.Passed {
		return "OK: " + strconv.Itoa(r.Runs) + " cases passed"
	}
	var b strings.Builder
	b.WriteString("FAILED after " + strconv.Itoa(r.Runs) + " cases (seed " + strconv.FormatUint(r.Seed, 10) + ")\n")
	b.WriteString("  original: " + Show(r.Original) + "\n")
	b.WriteString("  shrunk:   " + Show(r.Shrunk) + "  (" + strconv.Itoa(r.Steps) + " shrink steps, " + strconv.Itoa(r.Tried) + " tried)\n")
	b.WriteString("  because:  " + r.Err + "\n")
	b.WriteString("  replay:   brine.Config{Seed: " + strconv.FormatUint(r.Seed, 10) + ", Size: " + strconv.Itoa(r.Size) + ", Runs: 1}")
	return b.String()
}

// TB is the slice of *testing.T that Run needs.
type TB interface {
	Errorf(format string, args ...any)
}

// Run is the one-liner for tests: check prop and fail t with a report.
func Run(t TB, gens []Gen, prop Prop, cfg Config) Result {
	res := Check(gens, prop, cfg)
	if !res.Passed {
		t.Errorf("property failed:\n%s", res.Report())
	}
	return res
}

// Show formats a generated value for humans.
func Show(v any) string {
	switch x := v.(type) {
	case nil:
		return "nil"
	case string:
		return strconv.Quote(x)
	case int:
		return strconv.Itoa(x)
	case int64:
		return strconv.FormatInt(x, 10)
	case uint:
		return strconv.FormatUint(uint64(x), 10)
	case uint64:
		return strconv.FormatUint(x, 10)
	case bool:
		return strconv.FormatBool(x)
	case address:
		s := string(x)
		for i := 0; i < addrPool; i++ {
			if AddressN(i) == x {
				return "addr" + strconv.Itoa(i)
			}
		}
		return s
	case chain.Coin:
		return x.String()
	case Step:
		if x.Arg == nil {
			return x.Name + "()"
		}
		return x.Name + "(" + Show(x.Arg) + ")"
	case error:
		return x.Error()
	case []any:
		parts := make([]string, len(x))
		for i, e := range x {
			parts[i] = Show(e)
		}
		return "[" + strings.Join(parts, ", ") + "]"
	}
	return "?"
}

// Typed accessors for use inside properties.
func ArgInt(args []any, i int) int         { return args[i].(int) }
func ArgBool(args []any, i int) bool       { return args[i].(bool) }
func ArgString(args []any, i int) string   { return args[i].(string) }
func ArgAddress(args []any, i int) address { return args[i].(address) }
func ArgCoin(args []any, i int) chain.Coin { return args[i].(chain.Coin) }
func ArgList(args []any, i int) []any      { return args[i].([]any) }

func itoa(i int) string { return strconv.Itoa(i) }

// Typed property adapters (this Gno version has no generics, so they are
// spelled out per shape). Write the property with real parameter types:
//
//	brine.Run(t, []brine.Gen{brine.Int(0, 9), brine.Int(0, 9)},
//		brine.PropInt2(func(a, b int) error { ... }), cfg)
func PropInt(f func(a int) error) Prop {
	return func(a []any) error { return f(a[0].(int)) }
}

func PropInt2(f func(a, b int) error) Prop {
	return func(a []any) error { return f(a[0].(int), a[1].(int)) }
}

// PropInts passes every argument as an int (all gens must be Int/Amount).
func PropInts(f func(xs []int) error) Prop {
	return func(a []any) error {
		xs := make([]int, len(a))
		for i := range a {
			xs[i] = a[i].(int)
		}
		return f(xs)
	}
}

func PropString(f func(s string) error) Prop {
	return func(a []any) error { return f(a[0].(string)) }
}
