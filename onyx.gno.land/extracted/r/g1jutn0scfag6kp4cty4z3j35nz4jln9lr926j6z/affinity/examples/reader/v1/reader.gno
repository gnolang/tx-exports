// Package reader is the smallest consumer of the affinity graph: it imports
// the first generation, holds no state at all, and renders "people you may
// like" for any address.
//
// That is the whole point of the demo. A realm wanting discovery for its own
// users writes no graph, stores no edge and pays no deposit: one import and a
// read. Every edge written to the first generation, directly or through the
// second generation's write-through, shows up here on the next render.
package reader

import (
	"strconv"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v1"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
	gen1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/gen1/v0"
)

// Render is the home page, or ":<address>" for that address's suggestions.
func Render(path string) string {
	if path == "" {
		return md.H1("People you may like") +
			"A stateless reader of the affinity graph. Append " + md.InlineCode(":<address>") +
			" to this page to see who that address may like, from mutual ties two hops out.\n"
	}
	a := address(path)
	// graph.ValidAddress, not IsValid: bech32 also accepts the all-uppercase
	// spelling, which would render a page for a second identity nobody writes.
	if !graph.ValidAddress(a) {
		return md.H1("Not found") + "No such address: " + ui.Inline(path) + "\n"
	}
	r := gen1.Reader()
	out := md.H1("People " + ui.Addr(a) + " may like")
	t := ui.NewTable("who", "score", "mutual friends")
	for _, s := range r.Suggest("", a, 5) {
		t.Row(ui.Addr(s.Addr), strconv.Itoa(s.Score), strconv.Itoa(s.Via))
	}
	out += t.OrEmpty("Nobody yet.") + "\n"
	ties := r.Out("", a, 5)
	out += md.H2("Their own declarations")
	dt := ui.NewTable("for", "weight", "mutual")
	for _, e := range ties {
		dt.Row(ui.Addr(e.To), strconv.Itoa(e.Weight), strconv.Itoa(r.Mutual("", a, e.To)))
	}
	out += dt.OrEmpty("None.") + "\n"
	return out
}
