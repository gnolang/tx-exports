// Package harness is the Stiles test adapter for Tavern Points engine v2.
//
// It maps scenario ops to the engine's public API and states the engine's
// promises as invariants. Stiles calls New for a fresh engine on every run,
// inside the run's transaction, and throws it away afterwards.
//
// Ops: checkin | quest <nonce> | claim <amount>. Anything else is a rejected step.
package harness

import (
	"errors"
	"strconv"

	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/rules"
	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/spec"
	engine "gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/tavernpoints/v2"
)

type harness struct {
	eng *engine.Engine
	rs  rules.RuleSet
}

// New is the factory a realm registers with Stiles.
func New() spec.Harness { return &harness{} }

func (h *harness) Reset(rs rules.RuleSet) {
	h.rs = rs.Copy()
	h.eng = engine.New(engine.DefaultBudget)
}

func (h *harness) Apply(actor address, op string, args []string, height int64) error {
	switch op {
	case "checkin":
		if len(args) != 0 {
			return errors.New("checkin takes no args")
		}
		return h.eng.Act(h.rs, actor, "checkin", "", height)
	case "quest":
		if len(args) != 1 {
			return errors.New("quest takes one nonce")
		}
		return h.eng.Act(h.rs, actor, "quest", args[0], height)
	case "claim":
		if len(args) != 1 {
			return errors.New("claim takes one amount")
		}
		n, err := strconv.ParseInt(args[0], 10, 64)
		if err != nil {
			return errors.New("claim amount must be a number")
		}
		return h.eng.Claim(actor, n)
	}
	return errors.New("unknown op " + op)
}

func (h *harness) Invariants() []spec.Invariant {
	return []spec.Invariant{
		{ID: "INV-1", Severity: spec.Critical, Desc: "Credits paid out plus budget left always equal 10,000", Check: h.conservation},
		{ID: "INV-2", Severity: spec.Critical, Desc: "Nobody holds more credits than points they earned", Check: h.noOverclaim},
		{ID: "INV-3", Severity: spec.Critical, Desc: "The budget never goes negative", Check: h.budgetNonNegative},
		{ID: "INV-4", Severity: spec.High, Desc: "Every claim is recorded", Check: h.claimsRecorded},
	}
}

func (h *harness) Ledger() []rules.ActionRecord { return h.eng.Log() }

func (h *harness) Scores() []rules.ActorScore {
	var out []rules.ActorScore
	for _, a := range h.eng.Accounts() {
		if a.Points != 0 || hasActions(h.eng.Log(), a.Actor) {
			out = append(out, rules.ActorScore{Actor: a.Actor, Points: a.Points})
		}
	}
	rules.SortScores(out)
	return out
}

func (h *harness) conservation() error {
	total, left := h.eng.Budget()
	var paid int64
	for _, a := range h.eng.Accounts() {
		paid += a.Credits
	}
	if paid+left != total {
		return errors.New("credits " + itoa(paid) + " + budget left " + itoa(left) + " != " + itoa(total))
	}
	return nil
}

func (h *harness) noOverclaim() error {
	for _, a := range h.eng.Accounts() {
		if a.Credits > a.Points {
			return errors.New(a.Actor.String() + ": credits " + itoa(a.Credits) + " > points " + itoa(a.Points))
		}
	}
	return nil
}

func (h *harness) budgetNonNegative() error {
	if _, left := h.eng.Budget(); left < 0 {
		return errors.New("budget left " + itoa(left))
	}
	return nil
}

func (h *harness) claimsRecorded() error {
	for _, a := range h.eng.Accounts() {
		if a.Claimed != a.Credits {
			return errors.New(a.Actor.String() + ": claimed " + itoa(a.Claimed) + " != credits " + itoa(a.Credits))
		}
	}
	return nil
}

func hasActions(log []rules.ActionRecord, actor address) bool {
	for _, r := range log {
		if r.Actor == actor {
			return true
		}
	}
	return false
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }
