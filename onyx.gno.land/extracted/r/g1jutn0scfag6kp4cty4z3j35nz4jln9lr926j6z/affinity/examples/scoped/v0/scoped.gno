// Package scoped is an ecosystem running its own copy of the affinity graph:
// a graph that may only write scopes starting with "example:", attached to
// the first generation in FOLLOW mode.
//
// It inherits every global edge instantly, including the ones written after
// it was deployed, and adds its own scoped edges, matches and clusters on
// top. Nothing it writes ever reaches the first generation, and it has no
// power at all over it: if the first generation is paused or frozen, this
// realm keeps reading it and keeps writing its own scope.
package scoped

import (
	"chain/runtime"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
	v1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
)

// Scope is the one scope this ecosystem writes.
const Scope = "example:"

var g = followV1()

func followV1() *graph.Graph {
	gr, err := graph.NewGraph(Scope, v1.Reader(), lineage.Follow)
	if err != nil {
		panic(err.Error())
	}
	return gr
}

func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("spoofed realm: cur is not the live crossing frame")
	}
	return cur.Previous().Address()
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// Set declares the caller's affinity for to, in this ecosystem only.
func Set(cur realm, to address, weight int) {
	must(g.Set(Scope, caller(cur), to, weight, runtime.ChainHeight()))
}

// Propose asks to match the caller with to, in this ecosystem only.
func Propose(cur realm, to address) {
	_, err := g.Propose(Scope, caller(cur), to, runtime.ChainHeight())
	must(err)
}

// Mutual reads either the inherited global graph (scope "") or this
// ecosystem's (Scope), through one graph.
func Mutual(scope string, a, b address) int { return g.Mutual(scope, a, b) }

// Matches is a's match list in this ecosystem.
func Matches(a address) int { return len(g.Matches(Scope, a)) }

// Render is the home page, or ":<address>" for both layers side by side.
func Render(path string) string {
	if path == "" {
		return md.H1("A scoped ecosystem") +
			"This realm runs its own affinity graph, attached to generation 1. It sees every " +
			"global edge as it is written and adds its own under " + md.InlineCode(Scope) +
			". Append " + md.InlineCode(":<address>") + " to compare both layers.\n\n" +
			ui.Action("Declare an affinity here", "Set", "to", "", "weight", "50") + "\n"
	}
	a := address(path)
	if !a.IsValid() {
		return md.H1("Not found") + "No such address: " + ui.Inline(path) + "\n"
	}
	return md.H1("Inherited, global") + v1.RenderAddress(g.View(), "", a) +
		md.H1("Our own, "+Scope) + v1.RenderAddress(g.View(), Scope, a)
}
