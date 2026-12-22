package proofmark

import (
	"errors"
	"strings"
	"testing"
)

func TestRandIsDeterministic(t *testing.T) {
	a, b := NewRand(42), NewRand(42)
	for i := 0; i < 50; i++ {
		if x, y := a.Uint64(), b.Uint64(); x != y {
			t.Fatalf("draw %d differs for the same seed: %d and %d", i, x, y)
		}
	}
	if NewRand(1).Uint64() == NewRand(2).Uint64() {
		t.Fatalf("seeds 1 and 2 gave the same first value")
	}
}

func TestInt64RangeStaysInside(t *testing.T) {
	r := NewRand(7)
	ranges := [][2]int64{{0, 0}, {-3, 3}, {5, 9}, {-9, -5}, {-9223372036854775808, 9223372036854775807}, {9223372036854775800, 9223372036854775807}}
	for _, rg := range ranges {
		for i := 0; i < 200; i++ {
			v := r.Int64Range(rg[0], rg[1])
			if v < rg[0] || v > rg[1] {
				t.Fatalf("Int64Range(%d, %d) returned %d", rg[0], rg[1], v)
			}
		}
	}
}

func TestIntRangeGeneratesAndShrinksInside(t *testing.T) {
	ranges := [][2]int64{{-5, 9}, {3, 40}, {-40, -3}, {0, 1}, {-9223372036854775808, 9223372036854775807}}
	for _, rg := range ranges {
		g := IntRange(rg[0], rg[1])
		r := NewRand(11)
		for size := 0; size <= 80; size++ {
			v := g.Generate(r, size).(int64)
			if v < rg[0] || v > rg[1] {
				t.Fatalf("IntRange(%d, %d) generated %d", rg[0], rg[1], v)
			}
			for _, c := range g.Shrink(v) {
				x := c.(int64)
				if x < rg[0] || x > rg[1] {
					t.Fatalf("IntRange(%d, %d) shrank %d to %d, outside the range", rg[0], rg[1], v, x)
				}
				if x == v {
					t.Fatalf("IntRange(%d, %d) offered %d as a shrink of itself", rg[0], rg[1], v)
				}
			}
		}
	}
}

func TestCheckPassesATrueProperty(t *testing.T) {
	res := Check(Config{Runs: 300}, []Gen{IntRange(-1000, 1000), IntRange(-1000, 1000)}, func(args []any) error {
		a, b := args[0].(int64), args[1].(int64)
		if a+b != b+a {
			return errors.New("addition is not commutative")
		}
		return nil
	})
	if !res.OK || res.Runs != 300 {
		t.Fatalf("expected 300 passing cases, got OK=%t Runs=%d", res.OK, res.Runs)
	}
}

func TestShrinksIntegerToTheBoundary(t *testing.T) {
	res := Check(Config{}, []Gen{IntRange(0, 1000000)}, func(args []any) error {
		if args[0].(int64) >= 100 {
			return errors.New("too big")
		}
		return nil
	})
	if res.OK {
		t.Fatalf("the property should fail")
	}
	if got := res.Args[0].(int64); got != 100 {
		t.Fatalf("smallest failing value should be 100, got %d (from %d)", got, res.Original[0].(int64))
	}
}

func TestShrinksNegativeRangeTowardItsNearEnd(t *testing.T) {
	res := Check(Config{}, []Gen{IntRange(-1000000, -1)}, func(args []any) error {
		if args[0].(int64) <= -250 {
			return errors.New("too negative")
		}
		return nil
	})
	if res.OK || res.Args[0].(int64) != -250 {
		t.Fatalf("smallest failing value should be -250, got OK=%t %v", res.OK, res.Args)
	}
}

func TestShrinksStringToOneCharacter(t *testing.T) {
	res := Check(Config{Runs: 400}, []Gen{StringOf("abcx", 30)}, func(args []any) error {
		if strings.Contains(args[0].(string), "x") {
			return errors.New("contains x")
		}
		return nil
	})
	if res.OK || res.Args[0].(string) != "x" {
		t.Fatalf("smallest failing string should be \"x\", got OK=%t %v", res.OK, res.Args)
	}
}

func TestShrinksSliceToFewestSimplestElements(t *testing.T) {
	res := Check(Config{Runs: 400}, []Gen{SliceOf(IntRange(0, 50), 20)}, func(args []any) error {
		if len(args[0].([]any)) >= 3 {
			return errors.New("three or more")
		}
		return nil
	})
	if res.OK {
		t.Fatalf("the property should fail")
	}
	xs := res.Args[0].([]any)
	if len(xs) != 3 {
		t.Fatalf("smallest failing slice should have 3 elements, got %d", len(xs))
	}
	for i, x := range xs {
		if x.(int64) != 0 {
			t.Fatalf("element %d should have shrunk to 0, got %d", i, x.(int64))
		}
	}
}

func TestShrinksOnlyTheArgumentThatMatters(t *testing.T) {
	res := Check(Config{Runs: 400}, []Gen{IntRange(0, 500), IntRange(0, 500)}, func(args []any) error {
		if args[1].(int64) > 30 {
			return errors.New("second is over 30")
		}
		return nil
	})
	if res.OK || res.Args[0].(int64) != 0 || res.Args[1].(int64) != 31 {
		t.Fatalf("expected (0, 31), got OK=%t %v", res.OK, res.Args)
	}
}

func TestPanicCountsAsFailure(t *testing.T) {
	res := Check(Config{}, []Gen{IntRange(0, 100)}, func(args []any) error {
		if args[0].(int64) > 10 {
			panic("boom")
		}
		return nil
	})
	if res.OK || res.Failure != "panic: boom" || res.Args[0].(int64) != 11 {
		t.Fatalf("expected failure 'panic: boom' at 11, got OK=%t %q %v", res.OK, res.Failure, res.Args)
	}
}

func TestSameSeedSameReport(t *testing.T) {
	run := func(seed uint64) string {
		return Check(Config{Seed: seed}, []Gen{ASCII(20), IntRange(-50, 50)}, func(args []any) error {
			if len(args[0].(string)) > 4 && args[1].(int64) < -3 {
				return errors.New("long and negative")
			}
			return nil
		}).Report()
	}
	if run(9) != run(9) {
		t.Fatalf("the same seed produced two different reports")
	}
	if !strings.Contains(run(9), "seed 9") {
		t.Fatalf("the report should name its seed: %s", run(9))
	}
}

func TestOneOfShrinksTowardEarlierValues(t *testing.T) {
	g := OneOf("a", "b", "c")
	got := g.Shrink("c")
	if len(got) != 2 || got[0].(string) != "a" || got[1].(string) != "b" {
		t.Fatalf("\"c\" should shrink to [a b], got %v", got)
	}
	if g.Shrink("a") != nil {
		t.Fatalf("the first value has nothing simpler")
	}
}

func TestActorsAreDistinctAndStable(t *testing.T) {
	if Actor(0) == Actor(1) {
		t.Fatalf("actor0 and actor1 share an address")
	}
	if Actor(2) != Actor(2) {
		t.Fatalf("Actor(2) is not stable")
	}
	if !Actor(0).IsValid() {
		t.Fatalf("Actor(0) is not a valid address: %s", string(Actor(0)))
	}
	g := Actors(3)
	if got := g.Format(Actor(1)); got != "actor1" {
		t.Fatalf("Actor(1) should print as actor1, got %s", got)
	}
}

type fakeT struct {
	message string
}

func (f *fakeT) Fatalf(format string, args ...any) {
	f.message = args[0].(string)
}

func TestForAllReportsThroughTheTestHandle(t *testing.T) {
	ok := &fakeT{}
	ForAll(ok, Config{}, []Gen{Bool()}, func(args []any) error { return nil })
	if ok.message != "" {
		t.Fatalf("a passing property should not fail the test: %s", ok.message)
	}
	bad := &fakeT{}
	ForAll(bad, Config{}, []Gen{Bool()}, func(args []any) error {
		if args[0].(bool) {
			return errors.New("true is not allowed")
		}
		return nil
	})
	if !strings.Contains(bad.message, "counterexample: (true)") || !strings.Contains(bad.message, "true is not allowed") {
		t.Fatalf("unexpected failure message: %q", bad.message)
	}
}

// ForAll must accept a real *testing.T.
func TestForAllAcceptsTestingT(t *testing.T) {
	ForAll(t, Config{Runs: 50}, []Gen{IntRange(1, 100)}, func(args []any) error {
		if args[0].(int64) <= 0 {
			return errors.New("not positive")
		}
		return nil
	})
}

func TestStringShrinkOffersEverySingleRemoval(t *testing.T) {
	want := map[string]bool{"bc": false, "ac": false, "ab": false}
	for _, c := range StringOf("abc", 10).Shrink("abc") {
		if _, ok := want[c.(string)]; ok {
			want[c.(string)] = true
		}
	}
	for s, seen := range want {
		if !seen {
			t.Fatalf("shrinking \"abc\" should offer %q", s)
		}
	}
}
