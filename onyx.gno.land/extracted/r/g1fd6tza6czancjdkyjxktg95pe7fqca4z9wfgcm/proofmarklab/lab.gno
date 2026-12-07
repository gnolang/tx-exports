// Package proofmarklab is a live demonstration of proofmark, a property-based
// testing library for Gno.
//
// The realm holds two versions of a small token ledger: one with a planted
// bug and one without. Calling Hunt runs proofmark against the buggy ledger
// inside the transaction: it generates random sequences of mints, burns and
// transfers, compares the ledger with a plain model after every step, and
// when they disagree it shrinks the sequence to the shortest one that still
// fails. The result is stored and shown by Render. HuntFixed does the same
// against the corrected ledger, where no sequence should fail.
package proofmarklab

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g1fd6tza6czancjdkyjxktg95pe7fqca4z9wfgcm/proofmark"
)

// ---- the system under test ----

// ledger is a minimal token ledger. With selfTransferBug set, a transfer from
// an address to itself credits the balance without debiting it, because both
// balances are read before either is written.
type ledger struct {
	balances        map[address]int64
	selfTransferBug bool
}

var errInsufficient = errors.New("insufficient balance")

func (l *ledger) Mint(to address, amount int64) {
	l.balances[to] += amount
}

func (l *ledger) Burn(from address, amount int64) error {
	if l.balances[from] < amount {
		return errInsufficient
	}
	l.balances[from] -= amount
	return nil
}

func (l *ledger) Transfer(from, to address, amount int64) error {
	fromBalance, toBalance := l.balances[from], l.balances[to]
	if fromBalance < amount {
		return errInsufficient
	}
	if from == to && !l.selfTransferBug {
		return nil
	}
	l.balances[from] = fromBalance - amount
	l.balances[to] = toBalance + amount
	return nil
}

// ---- the model and the machine ----

const actorCount = 3

// model is what the ledger should be: balances that only mints and burns can
// change in total.
type model struct {
	balances map[address]int64
}

func expectInsufficient(m *model, who address, amount int64, err error) error {
	short := m.balances[who] < amount
	if short && err == nil {
		return errors.New("the ledger accepted a spend of more than the balance")
	}
	if !short && err != nil {
		return errors.New("the ledger refused a spend the balance covers: " + err.Error())
	}
	return nil
}

func machine(selfTransferBug bool) proofmark.Machine {
	actor := proofmark.Actors(actorCount)
	amount := proofmark.IntRange(0, 100)
	return proofmark.Machine{
		Init: func() (any, any) {
			return &model{balances: map[address]int64{}}, &ledger{balances: map[address]int64{}, selfTransferBug: selfTransferBug}
		},
		MaxSteps: 12,
		Commands: []proofmark.Command{
			{
				Name: "Mint",
				Args: []proofmark.Gen{actor, amount},
				Run: func(sut any, args []any) (any, error) {
					sut.(*ledger).Mint(args[0].(address), args[1].(int64))
					return nil, nil
				},
				Next: func(m any, args []any, res any, err error) any {
					m.(*model).balances[args[0].(address)] += args[1].(int64)
					return m
				},
			},
			{
				Name: "Burn",
				Args: []proofmark.Gen{actor, amount},
				Run: func(sut any, args []any) (any, error) {
					return nil, sut.(*ledger).Burn(args[0].(address), args[1].(int64))
				},
				Post: func(m any, args []any, res any, err error) error {
					return expectInsufficient(m.(*model), args[0].(address), args[1].(int64), err)
				},
				Next: func(m any, args []any, res any, err error) any {
					if err == nil {
						m.(*model).balances[args[0].(address)] -= args[1].(int64)
					}
					return m
				},
			},
			{
				Name: "Transfer",
				Args: []proofmark.Gen{actor, actor, amount},
				Run: func(sut any, args []any) (any, error) {
					return nil, sut.(*ledger).Transfer(args[0].(address), args[1].(address), args[2].(int64))
				},
				Post: func(m any, args []any, res any, err error) error {
					return expectInsufficient(m.(*model), args[0].(address), args[2].(int64), err)
				},
				Next: func(m any, args []any, res any, err error) any {
					if err == nil {
						mm := m.(*model)
						mm.balances[args[0].(address)] -= args[2].(int64)
						mm.balances[args[1].(address)] += args[2].(int64)
					}
					return m
				},
			},
		},
		Invariant: func(m any, sut any) error {
			for i := 0; i < actorCount; i++ {
				a := proofmark.Actor(i)
				if got, want := sut.(*ledger).balances[a], m.(*model).balances[a]; got != want {
					return errors.New("actor" + strconv.Itoa(i) + " holds " + strconv.FormatInt(got, 10) + ", should hold " + strconv.FormatInt(want, 10))
				}
			}
			return nil
		},
	}
}

// ---- stored results ----

// record is one finished hunt.
type record struct {
	ID          int
	Fixed       bool
	Seed        uint64
	Caller      address
	Height      int64
	Found       bool
	Runs        int
	Steps       []string
	Failure     string
	Shrinks     int
	OriginalLen int
}

// keep bounds how many hunts the realm stores; older ones are dropped.
const keep = 25

var (
	records []record
	total   int
)

const sequencesPerHunt = 100

func hunt(fixed bool, seed uint64) int {
	res := proofmark.CheckMachine(proofmark.Config{Runs: sequencesPerHunt, Seed: seed, MaxShrinks: 300}, machine(!fixed))
	total++
	rec := record{
		ID:          total,
		Fixed:       fixed,
		Seed:        res.Seed,
		Caller:      unsafe.PreviousRealm().Address(),
		Height:      runtime.ChainHeight(),
		Found:       !res.OK,
		Runs:        res.Runs,
		Failure:     res.Failure,
		Shrinks:     res.Shrinks,
		OriginalLen: res.OriginalLen,
	}
	for _, s := range res.Steps {
		rec.Steps = append(rec.Steps, res.FormatStep(s))
	}
	records = append(records, rec)
	if len(records) > keep {
		records = records[len(records)-keep:]
	}
	return rec.ID
}

// Hunt runs proofmark against the ledger that has the planted bug and stores
// the result. Any seed works; the same seed always gives the same result.
// It returns the id of the stored hunt.
func Hunt(cur realm, seed uint64) int {
	return hunt(false, seed)
}

// HuntFixed runs the same hunt against the corrected ledger.
func HuntFixed(cur realm, seed uint64) int {
	return hunt(true, seed)
}

// ---- pages ----

const realmPath = "/r/g1fd6tza6czancjdkyjxktg95pe7fqca4z9wfgcm/proofmarklab"

func find(id int) (record, bool) {
	for _, r := range records {
		if r.ID == id {
			return r, true
		}
	}
	return record{}, false
}

func outcome(r record) string {
	if r.Found {
		return "bug found in " + strconv.Itoa(len(r.Steps)) + " steps"
	}
	return "no failure in " + strconv.Itoa(r.Runs) + " sequences"
}

func target(r record) string {
	if r.Fixed {
		return "corrected ledger"
	}
	return "ledger with the planted bug"
}

// Render shows the home page for "" and one hunt for "hunt/<id>".
func Render(path string) string {
	if strings.HasPrefix(path, "hunt/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "hunt/"))
		if err == nil {
			if r, ok := find(id); ok {
				return renderHunt(r)
			}
		}
		return "# Hunt not found\n\nOnly the last " + strconv.Itoa(keep) + " hunts are kept. [Back to the lab](" + realmPath + ")\n"
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# proofmark lab\n\n")
	b.WriteString("proofmark is a property-based testing library for Gno. You describe what your code should do; it generates inputs, finds one that breaks the description, and shrinks it to the smallest case that still fails.\n\n")
	b.WriteString("This realm runs it on chain. It holds a small token ledger with one planted bug: a transfer from an address to itself credits the balance without debiting it. Each hunt generates " + strconv.Itoa(sequencesPerHunt) + " random sequences of mints, burns and transfers, compares the ledger with a plain model after every step, and reports the shortest sequence that makes them disagree.\n\n")
	b.WriteString("## Run a hunt\n\n")
	b.WriteString("- [Hunt the planted bug](" + realmPath + "$help&func=Hunt): pick any seed.\n")
	b.WriteString("- [Hunt the corrected ledger](" + realmPath + "$help&func=HuntFixed): the same test, no failure expected.\n\n")
	b.WriteString("The same seed always produces the same result, so a failure found here can be replayed anywhere.\n\n")
	b.WriteString("## Recent hunts\n\n")
	if len(records) == 0 {
		b.WriteString("No hunts yet.\n\n")
	} else {
		b.WriteString("| Hunt | Target | Seed | Result |\n|---|---|---|---|\n")
		for i := len(records) - 1; i >= 0; i-- {
			r := records[i]
			b.WriteString("| [#" + strconv.Itoa(r.ID) + "](" + realmPath + ":hunt/" + strconv.Itoa(r.ID) + ") | " + target(r) + " | " + strconv.FormatUint(r.Seed, 10) + " | " + outcome(r) + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## Use it in your own tests\n\n")
	b.WriteString("```go\nimport \"gno.land/p/g1fd6tza6czancjdkyjxktg95pe7fqca4z9wfgcm/proofmark\"\n\nfunc TestReverseTwiceIsIdentity(t *testing.T) {\n\tproofmark.ForAll(t, proofmark.Config{}, []proofmark.Gen{proofmark.ASCII(40)}, func(args []any) error {\n\t\ts := args[0].(string)\n\t\tif reverse(reverse(s)) != s {\n\t\t\treturn errors.New(\"reversing twice changed the string\")\n\t\t}\n\t\treturn nil\n\t})\n}\n```\n\n")
	b.WriteString("Source: [package](/p/g1fd6tza6czancjdkyjxktg95pe7fqca4z9wfgcm/proofmark) and [this realm](" + realmPath + "$source).\n")
	return b.String()
}

func renderHunt(r record) string {
	var b strings.Builder
	b.WriteString("# Hunt #" + strconv.Itoa(r.ID) + "\n\n")
	b.WriteString("- Target: " + target(r) + "\n")
	b.WriteString("- Seed: " + strconv.FormatUint(r.Seed, 10) + "\n")
	b.WriteString("- Block: " + strconv.FormatInt(r.Height, 10) + "\n")
	b.WriteString("- Called by: " + string(r.Caller) + "\n\n")
	if !r.Found {
		b.WriteString("All " + strconv.Itoa(r.Runs) + " sequences passed: the ledger and the model agreed after every step.\n\n")
	} else {
		b.WriteString("The ledger and the model disagreed on sequence " + strconv.Itoa(r.Runs) + ". Shortest sequence that still fails:\n\n```\n")
		for i, s := range r.Steps {
			b.WriteString(strconv.Itoa(i+1) + ". " + s + "\n")
		}
		b.WriteString("```\n\n")
		b.WriteString("Failure: " + r.Failure + "\n\n")
		if r.Shrinks > 0 {
			b.WriteString("Shrunk " + strconv.Itoa(r.Shrinks) + " times from a sequence of " + strconv.Itoa(r.OriginalLen) + " steps.\n\n")
		}
	}
	b.WriteString("[Back to the lab](" + realmPath + ")\n")
	return b.String()
}
