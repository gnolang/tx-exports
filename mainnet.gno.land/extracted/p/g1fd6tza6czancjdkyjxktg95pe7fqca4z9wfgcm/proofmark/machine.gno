package proofmark

import (
	"errors"
	"strconv"
	"strings"
)

// A Machine tests a stateful system by running random sequences of commands
// against it and against a simple model of what it should do, and comparing
// the two after every step. This is where bugs that need a particular order of
// calls show up: a transfer after an approval, a withdrawal after a refund.
type Machine struct {
	// Init returns a fresh model and a fresh system under test. It runs once
	// per generated sequence and once per shrink attempt, so it must not share
	// state between calls.
	Init func() (model any, sut any)
	// Commands are the operations a sequence may contain.
	Commands []Command
	// Invariant, when set, is checked after every step. Return an error when
	// the system has reached a state that should be impossible.
	Invariant func(model any, sut any) error
	// MaxSteps bounds the length of a sequence. Default 20.
	MaxSteps int
}

// Command is one operation of a Machine.
type Command struct {
	// Name is printed in reports.
	Name string
	// Args generates the operation's arguments.
	Args []Gen
	// Pre, when set, says whether the command makes sense in the model's
	// current state. Steps whose Pre is false are not generated, and are
	// dropped when a shrunk sequence no longer satisfies them.
	Pre func(model any, args []any) bool
	// Run performs the operation on the system under test. A panic inside Run
	// is caught and passed on as an error, since Gno code often rejects a call
	// by panicking.
	Run func(sut any, args []any) (result any, err error)
	// Post, when set, compares what the system did with what the model, in its
	// state before the step, says it should have done.
	Post func(model any, args []any, result any, err error) error
	// Next, when set, returns the model's state after the step. It may update
	// the model in place and return it.
	Next func(model any, args []any, result any, err error) any
}

// Step is one command of a sequence together with its arguments.
type Step struct {
	Cmd  int
	Args []any
}

// MachineResult describes a finished Machine run.
type MachineResult struct {
	// OK is true when every sequence passed.
	OK bool
	// Runs is the number of sequences tried, including the failing one.
	Runs int
	// Seed is the seed the run used.
	Seed uint64
	// Steps is the shortest failing sequence found; nil when OK. Its last step
	// is the one that failed.
	Steps []Step
	// OriginalLen is the length of the failing sequence before shrinking.
	OriginalLen int
	// Failure says what went wrong at the last step.
	Failure string
	// Shrinks counts the simplifications that kept the sequence failing.
	Shrinks int
	// Tries counts every candidate sequence the shrinker ran.
	Tries int

	machine Machine
}

// CheckMachine runs random command sequences against m and, on the first
// failure, shrinks the sequence to the shortest and simplest one it can find
// that still fails.
func CheckMachine(cfg Config, m Machine) MachineResult {
	cfg = cfg.withDefaults()
	if m.Init == nil || len(m.Commands) == 0 {
		panic("proofmark: a Machine needs Init and at least one Command")
	}
	if m.MaxSteps <= 0 {
		m.MaxSteps = 20
	}
	rnd := NewRand(cfg.Seed)
	for run := 0; run < cfg.Runs; run++ {
		steps, failure := generateSequence(m, rnd, cfg.sizeFor(run))
		if failure == "" {
			continue
		}
		res := MachineResult{Runs: run + 1, Seed: cfg.Seed, OriginalLen: len(steps), machine: m}
		res.Steps, res.Failure, res.Shrinks, res.Tries = shrinkSequence(cfg, m, steps, failure)
		return res
	}
	return MachineResult{OK: true, Runs: cfg.Runs, Seed: cfg.Seed, machine: m}
}

// runner holds one model and one system under test and applies steps to them.
type runner struct {
	m     Machine
	model any
	sut   any
}

func newRunner(m Machine) (r *runner, failure string) {
	r = &runner{m: m}
	defer func() {
		if p := recover(); p != nil {
			failure = "Init panicked: " + panicText(p)
		}
	}()
	r.model, r.sut = m.Init()
	return r, ""
}

// allowed reports whether the step's precondition holds in the current model.
func (r *runner) allowed(s Step) (ok bool) {
	pre := r.m.Commands[s.Cmd].Pre
	if pre == nil {
		return true
	}
	defer func() {
		if p := recover(); p != nil {
			ok = false
		}
	}()
	return pre(r.model, s.Args)
}

// apply performs one step and returns a non-empty failure when the system and
// the model disagree, the invariant breaks, or the model's own code panics.
func (r *runner) apply(s Step) (failure string) {
	c := r.m.Commands[s.Cmd]
	result, err := runCommand(c, r.sut, s.Args)
	defer func() {
		if p := recover(); p != nil {
			failure = "the model panicked: " + panicText(p)
		}
	}()
	if c.Post != nil {
		if perr := c.Post(r.model, s.Args, result, err); perr != nil {
			return perr.Error()
		}
	}
	if c.Next != nil {
		r.model = c.Next(r.model, s.Args, result, err)
	}
	if r.m.Invariant != nil {
		if ierr := r.m.Invariant(r.model, r.sut); ierr != nil {
			return "invariant broken: " + ierr.Error()
		}
	}
	return ""
}

func runCommand(c Command, sut any, args []any) (result any, err error) {
	defer func() {
		if p := recover(); p != nil {
			result, err = nil, errors.New("panic: "+panicText(p))
		}
	}()
	return c.Run(sut, args)
}

// generateSequence builds a sequence step by step, running each step as it is
// chosen so preconditions see the model's real state. It returns the steps run
// so far and the failure of the last one, or "" when the whole sequence passed.
func generateSequence(m Machine, rnd *Rand, size int) ([]Step, string) {
	r, failure := newRunner(m)
	if failure != "" {
		return nil, failure
	}
	n := 1 + rnd.Intn(m.MaxSteps)
	steps := make([]Step, 0, n)
	for len(steps) < n {
		s, ok := pickStep(r, rnd, size)
		if !ok {
			break
		}
		steps = append(steps, s)
		if failure := r.apply(s); failure != "" {
			return steps, failure
		}
	}
	return steps, ""
}

// pickStep draws commands until one is allowed in the current model state.
func pickStep(r *runner, rnd *Rand, size int) (Step, bool) {
	for attempt := 0; attempt < 20; attempt++ {
		ci := rnd.Intn(len(r.m.Commands))
		gens := r.m.Commands[ci].Args
		args := make([]any, len(gens))
		for i, g := range gens {
			args[i] = g.Generate(rnd, size)
		}
		s := Step{Cmd: ci, Args: args}
		if r.allowed(s) {
			return s, true
		}
	}
	return Step{}, false
}

// replay runs steps from a fresh state, skipping any whose precondition no
// longer holds. It returns the steps actually run up to and including the
// first failing one, and that failure; failure is "" when nothing failed.
func replay(m Machine, steps []Step) (ran []Step, failure string) {
	r, failure := newRunner(m)
	if failure != "" {
		return nil, failure
	}
	for _, s := range steps {
		if !r.allowed(s) {
			continue
		}
		ran = append(ran, s)
		if failure := r.apply(s); failure != "" {
			return ran, failure
		}
	}
	return ran, ""
}

// shrinkSequence first removes runs of steps, largest first, then simplifies
// the arguments of the steps that remain one at a time, then replaces every
// occurrence of one value with a simpler one together (a failure that needs the
// same account in three places cannot be simplified one place at a time). It
// keeps every change after which the sequence still fails.
func shrinkSequence(cfg Config, m Machine, steps []Step, first string) ([]Step, string, int, int) {
	best, failure := steps, first
	shrinks, tries := 0, 0
	try := func(candidate []Step) bool {
		if tries >= cfg.MaxShrinks {
			return false
		}
		tries++
		ran, f := replay(m, candidate)
		if f == "" {
			return false
		}
		best, failure = ran, f
		shrinks++
		return true
	}
	improved := true
	for improved && tries < cfg.MaxShrinks {
		improved = false
		for chunk := len(best) / 2; chunk >= 1 && !improved; chunk /= 2 {
			for start := 0; start+chunk <= len(best); start++ {
				candidate := make([]Step, 0, len(best)-chunk)
				candidate = append(candidate, best[:start]...)
				candidate = append(candidate, best[start+chunk:]...)
				if try(candidate) {
					improved = true
					break
				}
			}
		}
		if improved {
			continue
		}
		for si := 0; si < len(best) && !improved; si++ {
			gens := m.Commands[best[si].Cmd].Args
			for ai := 0; ai < len(gens) && !improved; ai++ {
				for _, c := range gens[ai].Shrink(best[si].Args[ai]) {
					candidate := make([]Step, len(best))
					copy(candidate, best)
					args := cloneSlice(best[si].Args)
					args[ai] = c
					candidate[si] = Step{Cmd: best[si].Cmd, Args: args}
					if try(candidate) {
						improved = true
						break
					}
				}
			}
		}
		if improved {
			continue
		}
		for si := 0; si < len(best) && !improved; si++ {
			gens := m.Commands[best[si].Cmd].Args
			for ai := 0; ai < len(gens) && !improved; ai++ {
				v := best[si].Args[ai]
				if !isComparable(v) {
					continue
				}
				for _, c := range gens[ai].Shrink(v) {
					candidate, replaced := substitute(m, best, v, c)
					if replaced < 2 {
						continue
					}
					if try(candidate) {
						improved = true
						break
					}
				}
			}
		}
	}
	return best, failure, shrinks, tries
}

// isComparable reports whether v can be compared with ==.
func isComparable(v any) bool {
	switch v.(type) {
	case string, bool, int, int64, uint64, address:
		return true
	}
	return false
}

// substitute returns steps with every argument equal to v replaced by c, at
// each position whose generator itself offers c as a simpler form of v. It
// also returns how many arguments it replaced.
func substitute(m Machine, steps []Step, v, c any) ([]Step, int) {
	out := make([]Step, len(steps))
	replaced := 0
	for si, s := range steps {
		gens := m.Commands[s.Cmd].Args
		args := cloneSlice(s.Args)
		for ai, a := range args {
			if ai >= len(gens) || !isComparable(a) || a != v || !offers(gens[ai], v, c) {
				continue
			}
			args[ai] = c
			replaced++
		}
		out[si] = Step{Cmd: s.Cmd, Args: args}
	}
	return out, replaced
}

// offers reports whether g lists c among the simpler forms of v.
func offers(g Gen, v, c any) bool {
	for _, x := range g.Shrink(v) {
		if isComparable(x) && x == c {
			return true
		}
	}
	return false
}

// FormatStep prints one step as Name(arg, arg).
func (r MachineResult) FormatStep(s Step) string {
	c := r.machine.Commands[s.Cmd]
	parts := make([]string, len(s.Args))
	for i, a := range s.Args {
		if i < len(c.Args) {
			parts[i] = c.Args[i].Format(a)
		} else {
			parts[i] = FormatValue(a)
		}
	}
	return c.Name + "(" + strings.Join(parts, ", ") + ")"
}

// Report is a readable account of the run, for logs and failure messages.
func (r MachineResult) Report() string {
	if r.OK {
		return "passed " + strconv.Itoa(r.Runs) + " sequences (seed " + strconv.FormatUint(r.Seed, 10) + ")"
	}
	var b strings.Builder
	b.WriteString("sequence failed on run " + strconv.Itoa(r.Runs) + " (seed " + strconv.FormatUint(r.Seed, 10) + ")\n")
	for i, s := range r.Steps {
		b.WriteString("  " + strconv.Itoa(i+1) + ". " + r.FormatStep(s) + "\n")
	}
	b.WriteString("  failure: " + r.Failure + "\n")
	if r.Shrinks > 0 {
		b.WriteString("  shrunk " + strconv.Itoa(r.Shrinks) + " times from a sequence of " + strconv.Itoa(r.OriginalLen) + " steps\n")
	}
	return b.String()
}

// ForAllSequences runs CheckMachine and fails the test with the report when a
// sequence fails.
func ForAllSequences(t TB, cfg Config, m Machine) {
	res := CheckMachine(cfg, m)
	if !res.OK {
		t.Fatalf("%s", res.Report())
	}
}
