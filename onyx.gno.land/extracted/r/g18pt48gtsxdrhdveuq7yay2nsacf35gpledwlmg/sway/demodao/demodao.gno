// Package demodao is a small demo DAO that keeps its voting power in the
// Sway ledger and reports every change to the Sway checker realm.
//
// Five demo members are created at start. Real accounts can also Join and
// hand their votes over. The operator (the account that calls Setup first)
// acts for the demo members, so the story can be shown with one wallet.
package demodao

import (
	"strconv"
	"strings"

	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/ledger"
	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/power"
	"gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway"
)

const swayLink = "/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway"

var (
	book     = ledger.New(power.Threshold{Num: 1, Den: 2}, 2, false)
	operator address
	demo     = map[string]bool{}
)

func init() {
	seed := []power.Holder{
		{ID: "bob", Weight: 30},
		{ID: "ann", Weight: 20},
		{ID: "cy", Weight: 20},
		{ID: "di", Weight: 15},
		{ID: "ed", Weight: 15},
	}
	for _, h := range seed {
		if err := book.SetWeight(h.ID, h.Weight); err != nil {
			panic(err.Error())
		}
		demo[h.ID] = true
	}
}

// report sends the current voting power to Sway.
func report(cur realm, cause string) {
	sway.Report(cross(cur), book.Holders(), book.Delegations(), book.Threshold, book.SmallGroup, cause)
}

func callerID(cur realm) string {
	return string(cur.Previous().Address())
}

func requireOperator(cur realm) {
	if operator == "" || cur.Previous().Address() != operator {
		panic("demodao: only the operator can do this")
	}
}

// Setup makes the caller the operator and sends the first report. It works once.
func Setup(cur realm) {
	if operator != "" {
		panic("demodao: already set up")
	}
	operator = cur.Previous().Address()
	report(cur, "setup: 5 demo members")
}

// DemoDelegate lets the operator hand a demo member's votes to another member.
func DemoDelegate(cur realm, from, to string) {
	requireOperator(cur)
	if !demo[from] {
		panic("demodao: the operator can only act for demo members")
	}
	if err := book.Delegate(from, to); err != nil {
		panic(err.Error())
	}
	report(cur, from+" handed votes to "+to)
}

// DemoUndelegate lets the operator take a demo member's votes back.
func DemoUndelegate(cur realm, from string) {
	requireOperator(cur)
	if !demo[from] {
		panic("demodao: the operator can only act for demo members")
	}
	book.Undelegate(from)
	report(cur, from+" took votes back")
}

// SetGuard switches the guard on or off. With the guard on, the DAO refuses
// any change that would let one member pass proposals alone.
func SetGuard(cur realm, on bool) {
	requireOperator(cur)
	book.Guard = on
}

// Join adds the caller as a member with 1 to 30 votes.
func Join(cur realm, votes int64) {
	id := callerID(cur)
	if votes < 1 || votes > 30 {
		panic("demodao: votes must be between 1 and 30")
	}
	if book.IsMember(id) {
		panic("demodao: already a member")
	}
	if err := book.SetWeight(id, votes); err != nil {
		panic(err.Error())
	}
	report(cur, "new member "+id+" with "+strconv.FormatInt(votes, 10)+" votes")
}

// Delegate hands the caller's votes to another member.
func Delegate(cur realm, to string) {
	id := callerID(cur)
	if err := book.Delegate(id, to); err != nil {
		panic(err.Error())
	}
	report(cur, id+" handed votes to "+to)
}

// Undelegate takes the caller's votes back.
func Undelegate(cur realm) {
	id := callerID(cur)
	if !book.IsMember(id) {
		panic("demodao: not a member")
	}
	book.Undelegate(id)
	report(cur, id+" took votes back")
}

// WhatIf shows what a hand-over would change. It changes nothing.
func WhatIf(from, to string) string {
	before, after := book.WhatIfDelegate(from, to)
	out := "If " + from + " hands its votes to " + to + ": " + power.Badge(before) + " -> " + power.Badge(after)
	if after.Verdict == power.Red && before.Verdict != power.Red {
		out += ". Warning: " + after.Controllers[0].ID + " could then pass proposals alone."
	}
	return out
}

// Render shows the DAO's members and its Sway verdict.
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# Demo DAO\n\n")
	sb.WriteString("A demo DAO that keeps its votes in the Sway ledger. ")
	sb.WriteString("Rule: a proposal passes with " + power.RuleText(book.Threshold) + ".\n\n")
	if book.Guard {
		sb.WriteString("Guard: **on**. Changes that would let one member decide alone are refused.\n\n")
	} else {
		sb.WriteString("Guard: off.\n\n")
	}
	sb.WriteString("## Members and their own votes\n\n")
	d := book.Delegations()
	for _, h := range book.Holders() {
		line := "- " + h.ID + ": " + strconv.FormatInt(h.Weight, 10)
		if to, ok := d[h.ID]; ok {
			line += " (handed to " + to + ")"
		}
		sb.WriteString(line + "\n")
	}
	sb.WriteString("\n## Sway check\n\n")
	sb.WriteString(power.Markdown(book.Analyze(), book.Threshold))
	sb.WriteString("\n[Full Sway report](" + swayLink + ":check/gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/demodao) · ")
	sb.WriteString("[History](" + swayLink + ":history/gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/demodao)\n")
	return sb.String()
}
