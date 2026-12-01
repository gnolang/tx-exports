// Package gembok is the front page of the Gembok demo: one paragraph and links
// to the six packages it is made of. It has no API and no state other than its
// own namespace, which init reads from this realm's path, so the links are
// right on any chain it is deployed to (gnodev, Onyx, ...).
package gembok

import "strings"

var ns string // the <ns> of gno.land/r/<ns>/gembok

func init(cur realm) {
	ns = namespace(cur.PkgPath())
}

// namespace returns <ns> from "gno.land/r/<ns>/...".
func namespace(path string) string {
	const prefix = "gno.land/r/"
	if !strings.HasPrefix(path, prefix) {
		panic("gembok: unexpected realm path " + path)
	}
	rest := path[len(prefix):]
	i := strings.Index(rest, "/")
	if i <= 0 {
		panic("gembok: unexpected realm path " + path)
	}
	return rest[:i]
}

type entry struct {
	kind, name, role string
}

var entries = []entry{
	{"p", "gembok", "The library: `Lock` and `Counter`. Mutators take the caller's live `cur` and refuse anyone but the owner realm."},
	{"p", "gembok/peta", "`peta.Map`, an owner-bound ordered map built on the same `Lock`."},
	{"p", "pembanding", "The two weak counters kept for comparison: `Polos` (no guard) and `Implisit` (design A, checks `unsafe.CurrentRealm()`)."},
	{"r", "brankas", "Victim 1. Leaks a pointer to every object and runs visitor hooks; its page shows which objects were changed from outside."},
	{"r", "ceroboh", "Victim 2. Also exports a non-crossing function that re-creates its objects, so it was taken over (S21, the documented limit)."},
	{"r", "maling", "The thief. One crossing function per attack, with a journal of the ones that succeeded."},
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Gembok: /p/ objects only their owner realm can change\n\n")
	b.WriteString("*Gembok* is Indonesian for padlock. It is a small Gno library of objects whose mutators take the caller's " +
		"live `cur` (`Inc(0, cur)`) and refuse any realm but the one that created them, so a leaked pointer fails closed " +
		"instead of letting another realm write. The packages below are a live attack matrix: `maling` attacks the objects " +
		"that `brankas` leaks, plain objects and design A break, Gembok objects refuse, and `ceroboh` shows the case " +
		"Gembok does not cover (S21). This is not a VM bug: handing out pointers to mutable state is a documented mistake " +
		"(security guide §5.1a), and the draft PR gnolang/gno#6495 may change how the VM treats it. Source, tests, gas " +
		"numbers and the full matrix: [github.com/aoyamari/gembok](https://github.com/aoyamari/gembok).\n\n")
	b.WriteString("| Package | What it is |\n|---|---|\n")
	for _, e := range entries {
		path := "/" + e.kind + "/" + ns + "/" + e.name
		b.WriteString("| [" + e.kind + "/…/" + e.name + "](" + path + ") | " + e.role + " |\n")
	}
	return b.String()
}
