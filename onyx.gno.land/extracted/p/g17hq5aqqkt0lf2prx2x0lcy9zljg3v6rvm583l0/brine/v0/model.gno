package brine

// Stateful (model-based) testing: describe commands, Brine generates random
// command sequences, runs each against your system and your model, and when a
// sequence breaks it shrinks it (drop chunks of commands, then simplify
// arguments) to the shortest sequence that still breaks.

// Step is one generated command call: the command name and its argument.
type Step struct {
	Name string
	Arg  any
}

// Cmd is one operation of the system under test.
type Cmd struct {
	Name string
	// Arg generates the command's argument. Leave zero for no argument.
	Arg Gen
	// Run applies the command to the state returned by Machine.Init, and
	// returns an error if the real system disagrees with the model.
	Run func(state any, arg any) error
}

// Machine describes a stateful test.
type Machine struct {
	// Init returns a fresh state holding both the system and its model.
	Init func() any
	Cmds []Cmd
	// Invariant, if set, is checked after every command.
	Invariant func(state any) error
	// MaxCmds is the longest sequence generated (default 20).
	MaxCmds int
}

func (m Machine) stepGen() Gen {
	return Gen{
		Name: "step",
		Make: func(r *Rand, size int) any {
			c := m.Cmds[r.Intn(len(m.Cmds))]
			s := Step{Name: c.Name}
			if c.Arg.Make != nil {
				s.Arg = c.Arg.Make(r, size)
			}
			return s
		},
		Shrink: func(v any) []any {
			s := v.(Step)
			var out []any
			for _, c := range m.Cmds {
				if c.Name == s.Name && c.Arg.Shrink != nil {
					for _, a := range c.Arg.Shrink(s.Arg) {
						out = append(out, Step{Name: s.Name, Arg: a})
					}
				}
			}
			return out
		},
	}
}

func (m Machine) prop() Prop {
	return func(args []any) error {
		state := m.Init()
		for i, o := range args[0].([]any) {
			s := o.(Step)
			for _, c := range m.Cmds {
				if c.Name != s.Name {
					continue
				}
				err := c.Run(state, s.Arg)
				if err == nil && m.Invariant != nil {
					err = m.Invariant(state)
				}
				if err != nil {
					return stepErr(i+1, s, err)
				}
			}
		}
		return nil
	}
}

func stepErr(n int, s Step, err error) error {
	return &stepError{msg: "step " + itoa(n) + " " + Show(s) + ": " + err.Error()}
}

type stepError struct{ msg string }

func (e *stepError) Error() string { return e.msg }

// CheckMachine runs the stateful test. Result.Shrunk holds one value: the
// shrunk []any of Step.
func CheckMachine(m Machine, cfg Config) Result {
	n := m.MaxCmds
	if n <= 0 {
		n = 20
	}
	return Check([]Gen{SliceOf(m.stepGen(), n)}, m.prop(), cfg)
}

// RunMachine is CheckMachine for tests: it fails t with the report.
func RunMachine(t TB, m Machine, cfg Config) Result {
	res := CheckMachine(m, cfg)
	if !res.Passed {
		t.Errorf("stateful property failed:\n%s", res.Report())
	}
	return res
}
