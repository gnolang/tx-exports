// Package scoped is an ecosystem running its own copy of the affinity graph:
// a graph that may only write scopes starting with "example:", attached to
// the first generation in FOLLOW mode.
//
// It reads every global edge live, including the ones written after it was
// deployed, and owns "example:" outright: the first generation accepts any
// scope, so anybody could write "example:" rows there, and this graph hides
// them rather than mix somebody else's edges under its own matches and
// clusters. Nothing it writes ever reaches the first generation, and it has
// no power over it. If the first generation is frozen, this realm keeps
// reading it. If it is paused and migrated to an heir, the global rows it
// inherited leave with the migration; once the heir has registered its
// reader there, anybody may call Reparent and this graph reads through the
// heir instead, its own "example:" rows untouched, no redeploy needed.
package scoped

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v1"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/page/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/realmpath/v0"
	gen1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/gen1/v0"
)

// Scope is the one scope this ecosystem writes.
const Scope = "example:"

// realmPath is this realm's module line, for its own links.
const realmPath = "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/examples/scoped/v1"

var g = followV1()

func followV1() *graph.Graph {
	gr, err := graph.NewChild(Scope, gen1.Reader(), graph.Options{})
	if err != nil {
		panic(err.Error())
	}
	return gr
}

func caller(cur realm) address {
	// audit current_guard: safe, cur is the crossing function's own parameter,
	// which the runtime makes current on entry (gno AGENTS.md, interrealm).
	return cur.Previous().Address()
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// Set declares the caller's affinity for to, in this ecosystem only. Zero
// removes it.
func Set(cur realm, to address, weight int) {
	_, err := g.Set(Scope, caller(cur), to, weight, runtime.ChainHeight())
	must(err)
}

// Reparent moves this graph from the first generation, paused, onto the
// heir it registered (gen1.SetHeirReader). Anybody may call it: the target is
// not a parameter, it is whatever the first generation's own heir put there,
// and graph.Reparent checks again that it is an heir built directly over the
// parent this graph follows. Without it, a paused parent's global rows would
// vanish from here as they migrate.
func Reparent(cur realm) {
	caller(cur)
	next, ok := gen1.HeirReader()
	if !ok {
		panic("generation 1 has no registered heir reader to move to")
	}
	must(g.Reparent(next))
	chain.Emit("Reparented", "heir", gen1.Heir())
}

// Propose asks to match the caller with to, in this ecosystem only.
func Propose(cur realm, to address) {
	_, err := g.Propose(Scope, caller(cur), to, runtime.ChainHeight())
	must(err)
}

// Unmatch dissolves the caller's match with other, in this ecosystem.
func Unmatch(cur realm, other address) {
	must(g.Unmatch(Scope, caller(cur), other))
}

// Mutual reads either the inherited global graph (scope "") or this
// ecosystem's (Scope), through one graph.
func Mutual(scope string, a, b address) int { return g.Mutual(scope, a, b) }

// Matches is a's match list in this ecosystem.
func Matches(a address) []address {
	var out []address
	for _, m := range g.Matches(Scope, a, 0) {
		out = append(out, m.Addr)
	}
	return out
}

// Render is the home page, or ":<address>" for both layers side by side.
func Render(path string) string {
	if path == "" {
		return md.H1("A scoped ecosystem") +
			"This realm runs its own affinity graph, attached to generation 1. It reads every " +
			"global edge live and owns " + md.InlineCode(Scope) + " outright. Append " +
			md.InlineCode(":<address>") + " to compare both layers.\n\n" +
			ui.Action("Declare an affinity here", "Set", "to", "", "weight", "50") + " · " +
			ui.Action("Propose a match here", "Propose", "to", "") + "\n"
	}
	// The address pages link to ":<address>?scope=<scope>"; both layers are
	// shown whatever the scope, so only the address is read.
	req := realmpath.Parse(path)
	a := address(req.Path)
	if !graph.ValidAddress(a) {
		return md.H1("Not found") + "No such address: " + ui.Inline(req.Path) + "\n"
	}
	base := strings.TrimPrefix(realmPath, "gno.land")
	return md.H1("Inherited, global") + page.Address(g.View(), page.Options{Base: base}, a) +
		md.H1("Our own, "+Scope) + page.Address(g.View(), page.Options{Base: base, Scope: Scope}, a)
}
