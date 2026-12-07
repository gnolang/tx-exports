package proofmark

import (
	"errors"
	"strings"
	"testing"
)

// counter is a small system under test. With stickyAt set to a positive value,
// Reset silently does nothing while the count equals that value: a bug that
// only a particular sequence of calls reaches.
type counter struct {
	n        int64
	stickyAt int64
}

func (c *counter) Inc() { c.n++ }

func (c *counter) Dec() {
	if c.n == 0 {
		panic("counter is already zero")
	}
	c.n--
}

func (c *counter) Reset() {
	if c.stickyAt > 0 && c.n == c.stickyAt {
		return
	}
	c.n = 0
}

// counterMachine models the counter as a plain int64.
func counterMachine(stickyAt int64) Machine {
	return Machine{
		Init: func() (any, any) { return int64(0), &counter{stickyAt: stickyAt} },
		Commands: []Command{
			{
				Name: "Inc",
				Run:  func(sut any, args []any) (any, error) { sut.(*counter).Inc(); return nil, nil },
				Next: func(model any, args []any, res any, err error) any { return model.(int64) + 1 },
			},
			{
				Name: "Dec",
				Pre:  func(model any, args []any) bool { return model.(int64) > 0 },
				Run:  func(sut any, args []any) (any, error) { sut.(*counter).Dec(); return nil, nil },
				Post: func(model any, args []any, res any, err error) error { return err },
				Next: func(model any, args []any, res any, err error) any { return model.(int64) - 1 },
			},
			{
				Name: "Reset",
				Run:  func(sut any, args []any) (any, error) { sut.(*counter).Reset(); return nil, nil },
				Next: func(model any, args []any, res any, err error) any { return int64(0) },
			},
		},
		Invariant: func(model any, sut any) error {
			if got, want := sut.(*counter).n, model.(int64); got != want {
				return errors.New("counter and model disagree")
			}
			return nil
		},
	}
}

func TestMachinePassesACorrectSystem(t *testing.T) {
	res := CheckMachine(Config{Runs: 300}, counterMachine(0))
	if !res.OK || res.Runs != 300 {
		t.Fatalf("a correct counter should pass 300 sequences: %s", res.Report())
	}
}

func TestMachineShrinksToTheShortestFailingSequence(t *testing.T) {
	res := CheckMachine(Config{Runs: 2000, MaxShrinks: 2000}, counterMachine(3))
	if res.OK {
		t.Fatalf("the sticky Reset bug was not found in 2000 sequences")
	}
	names := make([]string, len(res.Steps))
	for i, s := range res.Steps {
		names[i] = res.FormatStep(s)
	}
	if got := strings.Join(names, " "); got != "Inc() Inc() Inc() Reset()" {
		t.Fatalf("shortest failing sequence should be three Inc then Reset, got: %s", got)
	}
	if !strings.Contains(res.Failure, "invariant broken") {
		t.Fatalf("the failure should name the invariant, got %q", res.Failure)
	}
}

func TestMachineNeverRunsACommandWhosePreconditionFails(t *testing.T) {
	// Dec panics on zero, and Dec's Post returns that error, so one Dec run
	// outside its precondition would fail this otherwise correct machine.
	for seed := uint64(1); seed <= 20; seed++ {
		res := CheckMachine(Config{Runs: 100, Seed: seed}, counterMachine(0))
		if !res.OK {
			t.Fatalf("seed %d: %s", seed, res.Report())
		}
	}
}

func TestMachineShrinksCommandArguments(t *testing.T) {
	// A bank that mis-credits deposits of 1000 or more.
	type bank struct{ total int64 }
	m := Machine{
		Init: func() (any, any) { return int64(0), &bank{} },
		Commands: []Command{{
			Name: "Deposit",
			Args: []Gen{IntRange(1, 1000000)},
			Run: func(sut any, args []any) (any, error) {
				amount := args[0].(int64)
				if amount >= 1000 {
					amount--
				}
				sut.(*bank).total += amount
				return nil, nil
			},
			Next: func(model any, args []any, res any, err error) any { return model.(int64) + args[0].(int64) },
		}},
		Invariant: func(model any, sut any) error {
			if sut.(*bank).total != model.(int64) {
				return errors.New("total and model disagree")
			}
			return nil
		},
	}
	res := CheckMachine(Config{Runs: 500, MaxShrinks: 2000}, m)
	if res.OK {
		t.Fatalf("the deposit bug was not found")
	}
	if len(res.Steps) != 1 || res.Steps[0].Args[0].(int64) != 1000 {
		t.Fatalf("expected the single step Deposit(1000), got: %s", res.Report())
	}
}

func TestMachineReportsAModelPanic(t *testing.T) {
	m := Machine{
		Init: func() (any, any) { return nil, nil },
		Commands: []Command{{
			Name: "Explode",
			Run:  func(sut any, args []any) (any, error) { return nil, nil },
			Next: func(model any, args []any, res any, err error) any { panic("model bug") },
		}},
	}
	res := CheckMachine(Config{Runs: 5}, m)
	if res.OK || res.Failure != "the model panicked: model bug" {
		t.Fatalf("expected a model panic report, got OK=%t %q", res.OK, res.Failure)
	}
}

func TestMachineSameSeedSameReport(t *testing.T) {
	a := CheckMachine(Config{Runs: 2000, Seed: 5, MaxShrinks: 2000}, counterMachine(3)).Report()
	b := CheckMachine(Config{Runs: 2000, Seed: 5, MaxShrinks: 2000}, counterMachine(3)).Report()
	if a != b {
		t.Fatalf("the same seed produced two different reports:\n%s\n%s", a, b)
	}
}

func TestForAllSequencesFailsTheTestWithTheSequence(t *testing.T) {
	bad := &fakeT{}
	ForAllSequences(bad, Config{Runs: 2000, MaxShrinks: 2000}, counterMachine(3))
	if !strings.Contains(bad.message, "4. Reset()") || !strings.Contains(bad.message, "seed 1") {
		t.Fatalf("unexpected failure message: %q", bad.message)
	}
}

func TestReplaySkipsStepsWhosePreconditionFails(t *testing.T) {
	// Dec (command 1) is not allowed on a fresh counter. Replaying it must run
	// nothing, not report the panic Dec would raise at zero.
	ran, failure := replay(counterMachine(0), []Step{{Cmd: 1}, {Cmd: 0}, {Cmd: 1}})
	if failure != "" {
		t.Fatalf("replay reported a failure for a step it should have skipped: %s", failure)
	}
	if len(ran) != 2 || ran[0].Cmd != 0 || ran[1].Cmd != 1 {
		t.Fatalf("replay should have run Inc then Dec, ran %d steps", len(ran))
	}
}

func TestMachineSimplifiesAValueUsedInSeveralPlaces(t *testing.T) {
	// The failure needs the SAME key in both steps, so neither step's key can
	// be simplified alone; both must move to the simplest key together.
	type store struct{ seen map[string]bool }
	key := OneOf("k0", "k1", "k2", "k3")
	m := Machine{
		Init: func() (any, any) { return nil, &store{seen: map[string]bool{}} },
		Commands: []Command{
			{
				Name: "Put",
				Args: []Gen{key},
				Run: func(sut any, args []any) (any, error) {
					sut.(*store).seen[args[0].(string)] = true
					return nil, nil
				},
			},
			{
				Name: "Check",
				Args: []Gen{key},
				Run: func(sut any, args []any) (any, error) {
					if sut.(*store).seen[args[0].(string)] {
						return nil, errors.New("key was put before")
					}
					return nil, nil
				},
				Post: func(model any, args []any, res any, err error) error { return err },
			},
		},
	}
	for seed := uint64(1); seed <= 12; seed++ {
		res := CheckMachine(Config{Runs: 400, Seed: seed, MaxShrinks: 1000}, m)
		if res.OK {
			t.Fatalf("seed %d: the failure was not found", seed)
		}
		got := ""
		for _, s := range res.Steps {
			got += res.FormatStep(s) + " "
		}
		if got != "Put(\"k0\") Check(\"k0\") " {
			t.Fatalf("seed %d: expected Put(k0) then Check(k0), got: %s", seed, got)
		}
	}
}
