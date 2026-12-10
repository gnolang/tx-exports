// Package board is a spike: can a rule from another realm be saved and
// called in a later transaction?
package board

import (
	"gno.land/p/nt/avl/v0"
)

// RuleFn takes plain values only, so a rule never receives a pointer into
// this realm's state.
type RuleFn func(requestID uint64, filler address, amount int64) bool

var (
	rules avl.Tree // realm path of the rule -> RuleFn
	last  string
)

// Register saves the caller's rule under the caller's own realm path.
func Register(cur realm, fn RuleFn) {
	caller := cur.Previous()
	if !caller.IsCode() {
		panic("only a realm can register a rule")
	}
	if fn == nil {
		panic("rule is nil")
	}
	rules.Set(caller.PkgPath(), fn)
}

// Check runs a saved rule and records the answer in this realm's state.
func Check(cur realm, rule string, requestID uint64, amount int64) bool {
	v := rules.Get(rule)
	if v == nil {
		panic("unknown rule: " + rule)
	}
	answer := v.(RuleFn)(requestID, cur.Previous().Address(), amount)
	if answer {
		last = rule + " said yes"
	} else {
		last = rule + " said no"
	}
	return answer
}

func Last() string { return last }

func Render(_ string) string { return "rules saved: " + itoa(rules.Size()) + "\n\nlast: " + last }

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	s := ""
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}
