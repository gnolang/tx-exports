package split

// Split — a weighted payment splitter whose legs sum to the amount exactly, and
// whose weights freeze at the first split.
//
// Three choices decide whether a splitter is fair:
//
//   * the legs must sum to the amount, exactly. Integer division loses a
//     remainder; a splitter that drops it silently keeps money that the caller
//     believed was distributed, and the loss is invisible unless you add the legs
//     up — which is what TestSharesSumToTheAmount does.
//   * the remainder goes to one named place: the largest weight, ties broken by
//     insertion order. "Anywhere" is the same as "somebody gets a free wei every
//     time", and a caller cannot predict it.
//   * the weights freeze at the first split. Adding a payee after money has moved
//     retroactively changes every earlier split's meaning.
//
// Each of those has a test that fails when the choice is reversed, and each was
// injected as a defect to prove the test fails.

import (
	"strconv"
)

// Payee is one row: who, weight, insertion order.
type Payee struct {
	Who    string
	Weight int64
	Seq    int64
}

// Plan is one splitter.
type Plan struct {
	Name   string
	Rows   []Payee
	Frozen bool
	Next   int64
}

var plans []Plan

func findP(name string) int {
	for i := 0; i < len(plans); i++ {
		if plans[i].Name == name {
			return i
		}
	}
	return -1
}

func mustP(name string) int {
	i := findP(name)
	if i < 0 {
		panic("split: no such plan: " + name)
	}
	return i
}

// Open creates a plan with no payees.
func Open(cur realm, name string) {
	if name == "" {
		panic("split: empty name")
	}
	if findP(name) >= 0 {
		panic("split: that plan already exists")
	}
	plans = append(plans, Plan{Name: name, Next: 1})
}

// AddPayee appends one payee. Weights must be positive; a duplicate address
// would otherwise be paid twice under two names.
func AddPayee(cur realm, name string, who string, weight int64) {
	p := mustP(name)
	if plans[p].Frozen {
		panic("split: the weights are frozen after the first split")
	}
	if who == "" {
		panic("split: empty payee")
	}
	if weight <= 0 {
		panic("split: weight must be positive")
	}
	for i := 0; i < len(plans[p].Rows); i++ {
		if plans[p].Rows[i].Who == who {
			panic("split: that payee is already on the plan")
		}
	}
	if len(plans[p].Rows) >= 64 {
		panic("split: plan is full")
	}
	seq := plans[p].Next
	plans[p].Next++
	plans[p].Rows = append(plans[p].Rows, Payee{Who: who, Weight: weight, Seq: seq})
}

// Share is one leg.
type Share struct {
	Who    string
	Amount int64
}

// TotalWeight is recomputed from the rows on every call.
func TotalWeight(name string) int64 {
	p := findP(name)
	if p < 0 {
		return 0
	}
	var t int64
	for i := 0; i < len(plans[p].Rows); i++ {
		t += plans[p].Rows[i].Weight
	}
	return t
}

// Shares computes the legs for amount. Every payee gets floor(amount*w/total);
// the remainder goes to the largest weight, ties broken by earlier insertion, so
// the legs sum to amount exactly.
func Shares(name string, amount int64) []Share {
	p := findP(name)
	if p < 0 {
		return nil
	}
	total := TotalWeight(name)
	if total <= 0 {
		return nil
	}
	out := []Share{}
	var paid int64
	big := -1
	for i := 0; i < len(plans[p].Rows); i++ {
		r := plans[p].Rows[i]
		amt := (amount * r.Weight) / total
		out = append(out, Share{Who: r.Who, Amount: amt})
		paid += amt
		if big < 0 || r.Weight > plans[p].Rows[big].Weight {
			big = i
		}
	}
	if big >= 0 {
		out[big].Amount += amount - paid
	}
	return out
}

// SplitOne freezes the plan (once) and returns the legs for amount. A plan with
// no payees cannot split: there would be nobody to hand the money to.
func SplitOne(cur realm, name string, amount int64) []Share {
	p := mustP(name)
	if amount <= 0 {
		panic("split: amount must be positive")
	}
	if len(plans[p].Rows) == 0 {
		panic("split: no payees to pay")
	}
	plans[p].Frozen = true
	return Shares(name, amount)
}

// ---- reads -----------------------------------------------------------------

func PlanCount() int { return len(plans) }

func PayeeCount(name string) int {
	p := findP(name)
	if p < 0 {
		return 0
	}
	return len(plans[p].Rows)
}

func IsFrozen(name string) bool {
	p := findP(name)
	if p < 0 {
		return false
	}
	return plans[p].Frozen
}

// SumOf is the legs' total, so the exactness claim is checkable from outside.
func SumOf(name string, amount int64) int64 {
	var t int64
	for _, s := range Shares(name, amount) {
		t += s.Amount
	}
	return t
}

// Render is the markdown view gnoweb shows.
func Render(path string) string {
	s := "# Split\n\nA weighted payment splitter whose legs sum to the amount exactly, and whose\nweights freeze at the first split.\n\n"
	if len(plans) == 0 {
		return s + "No plans yet.\n"
	}
	for i := 0; i < len(plans); i++ {
		pl := plans[i]
		s += "## " + pl.Name + "\n\n| payee | weight |\n|---|---|\n"
		for j := 0; j < len(pl.Rows); j++ {
			s += "| " + pl.Rows[j].Who + " | " + strconv.FormatInt(pl.Rows[j].Weight, 10) + " |\n"
		}
		s += "\ntotal weight " + strconv.FormatInt(TotalWeight(pl.Name), 10)
		if pl.Frozen {
			s += " · frozen"
		}
		s += "\n\n"
	}
	return s
}
