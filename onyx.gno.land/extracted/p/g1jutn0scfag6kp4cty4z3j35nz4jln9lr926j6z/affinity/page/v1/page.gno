// Package page renders an address's affinity page from any affinity.Reader:
// who they are tied to, who they may like, their matches, what they declared
// and what others declared about them.
//
// It used to live in the first-generation realm, so every realm reusing the
// layout imported that realm, and a layout fix meant a new generation of the
// graph. Here it is a pure library: the canonical realms, a scoped copy and
// any third party render through it, a fix is a new version of this package,
// and the graph's data never moves for it. Each section is its own function,
// so a realm that has more to say (the second generation's profile and tags)
// composes them around its own sections instead of appending below a page.
//
//	o := page.Options{Base: "/r/you/app", Scope: ""}
//	return page.Address(gen1.Reader(), o, addr)
//
// Live: r/moul/affinity/gen1, gen2 and examples/scoped render with it.
package page

import (
	"strconv"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
)

// Rows is how many rows each table on a page shows.
const Rows = 10

// Options say where a page links and what it offers.
type Options struct {
	// Base is the gnoweb path every address links to (Base + ":" + address).
	Base string
	// Actions, when not "", is the realm whose Set(scope, to, weight) and
	// Propose(scope, to) the page offers as links; "" offers none.
	Actions string
	// Scope is the scope read. A scope that fails affinity.ValidateScope
	// renders an error instead of a page, in every function here.
	Scope string
}

// bad is the error page for an invalid scope, or "" when the scope is fine.
// Every section checks it: a scope is printed in links and code spans, and
// the charset ValidateScope enforces is what makes that safe unescaped.
func (o Options) bad() string {
	if err := affinity.ValidateScope(o.Scope); err != nil {
		return md.H1("Bad scope") + ui.Inline(err.Error()) + "\n"
	}
	return ""
}

func (o Options) query() string {
	if o.Scope == "" {
		return ""
	}
	return "?scope=" + o.Scope
}

// Link is x's short form, linking to x's page in o.Scope. A Reader from
// anywhere may hand back anything as an address, so only a lowercase
// alphanumeric string becomes a link; anything else is shown escaped, with
// no link to carry it.
func Link(o Options, x address) string {
	s := x.String()
	for i := 0; i < len(s); i++ {
		if c := s[i]; !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9') {
			return ui.Inline(s)
		}
	}
	if s == "" {
		return ui.Inline("(none)")
	}
	return md.Link(ui.AddrText(x), o.Base+":"+s+o.query())
}

// Address is the whole page: Header, People, Suggested, Matches, Declared
// and DeclaredAbout, in that order.
func Address(r affinity.Reader, o Options, a address) string {
	if b := o.bad(); b != "" {
		return b
	}
	return Header(r, o, a) + People(r, o, a) + Suggested(r, o, a) + Matches(r, o, a) +
		Declared(r, o, a) + md.H2("Declared about them") + DeclaredAbout(r, o, a, "")
}

// Header is the title, a's scope and cluster, and the actions when offered.
func Header(r affinity.Reader, o Options, a address) string {
	if b := o.bad(); b != "" {
		return b
	}
	name := "global"
	if o.Scope != "" {
		name = o.Scope
	}
	// untrusted-render: a scope is checked against [a-z0-9:_-] by ValidateScope before any page is built
	out := md.H1("Affinity of " + ui.Addr(a))
	out += md.InlineCode(a.String()) + " · scope " + md.InlineCode(name) +
		" · cluster " + Link(o, r.Cluster(o.Scope, a)) + "\n\n"
	if o.Actions != "" {
		out += ui.ActionIn(o.Actions, "Declare an affinity for them", "Set", "to", a.String(), "scope", o.Scope, "weight", "50") +
			" · " + ui.ActionIn(o.Actions, "Propose a match", "Propose", "to", a.String(), "scope", o.Scope) + "\n\n"
	}
	return out
}

// People is a's mutual ties, strongest first.
func People(r affinity.Reader, o Options, a address) string {
	if b := o.bad(); b != "" {
		return b
	}
	t := ui.NewTable("who", "mutual affinity", "their cluster")
	for _, m := range r.Mutuals(o.Scope, a, Rows) {
		t.Row(Link(o, m.Addr), strconv.Itoa(m.Score), Link(o, r.Cluster(o.Scope, m.Addr)))
	}
	return md.H2("People") + t.OrEmpty("No mutual tie yet: both sides have to declare a positive weight.") + "\n"
}

// Suggested is who a may like, from mutual ties two hops out.
func Suggested(r affinity.Reader, o Options, a address) string {
	if b := o.bad(); b != "" {
		return b
	}
	t := ui.NewTable("who", "score", "via mutual friends")
	for _, s := range r.Suggest(o.Scope, a, Rows) {
		t.Row(Link(o, s.Addr), strconv.Itoa(s.Score), strconv.Itoa(s.Via))
	}
	return md.H2("People they may like") + t.OrEmpty("Nobody yet: suggestions come from mutual ties, two hops out.") + "\n"
}

// Matches is a's match list.
func Matches(r affinity.Reader, o Options, a address) string {
	if b := o.bad(); b != "" {
		return b
	}
	t := ui.NewTable("with", "mutual affinity")
	for _, m := range r.Matches(o.Scope, a, Rows) {
		t.Row(Link(o, m.Addr), strconv.Itoa(m.Score))
	}
	return md.H2("Matches") + t.OrEmpty("No match yet. Propose to somebody you share a mutual affinity with.") + "\n"
}

// Declared is what a declared, strongest first.
func Declared(r affinity.Reader, o Options, a address) string {
	if b := o.bad(); b != "" {
		return b
	}
	t := ui.NewTable("for", "weight", "mutual", "since block")
	for _, e := range r.Out(o.Scope, a, Rows) {
		t.Row(Link(o, e.To), strconv.Itoa(e.Weight), strconv.Itoa(r.Mutual(o.Scope, a, e.To)),
			strconv.FormatInt(e.Height, 10))
	}
	return md.H2("Declared") + t.OrEmpty("Nothing declared.") + "\n"
}

// DeclaredAbout is one page of a's in-edges, in address order, starting
// after after ("" for the first page), with a link to the next page when
// this one is full. Anybody can declare something about anybody, so the list
// is paged rather than ranked: a flood of vanity addresses cannot hide the
// rest. The link is Base + ":" + a + "?in=<last>" (with the scope); the realm
// routes it back here. No heading, so the realm titles each page itself.
func DeclaredAbout(r affinity.Reader, o Options, a, after address) string {
	if b := o.bad(); b != "" {
		return b
	}
	next := "?in="
	if o.Scope != "" {
		next = "?scope=" + o.Scope + "&in="
	}
	t := ui.NewTable("by", "weight")
	in := r.In(o.Scope, a, after, Rows)
	for _, e := range in {
		t.Row(Link(o, e.From), strconv.Itoa(e.Weight))
	}
	out := t.OrEmpty("Nobody has declared anything about them.") + "\n"
	if len(in) == Rows {
		out += md.Link("next "+strconv.Itoa(Rows), o.Base+":"+a.String()+next+in[len(in)-1].From.String()) + "\n"
	}
	return out
}
