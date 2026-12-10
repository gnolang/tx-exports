package gen2

import (
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v1"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/page/v0"
	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/realmpath/v0"
	gen1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/gen1/v0"
)

// Render routes the home page, ":<address>[?scope=<scope>]" and the in-edge
// pages ":<address>?in=<after>" the address page links to.
func Render(path string) string {
	req := realmpath.Parse(path)
	scope := req.Query.Get("scope")
	if err := abi.ValidateScope(scope); err != nil {
		return md.H1("Bad scope") + ui.Inline(err.Error()) + "\n"
	}
	if req.Path == "" {
		return renderHome()
	}
	a := address(req.Path)
	if !graph.ValidAddress(a) {
		return md.H1("Not found") + "No such address: " + ui.Inline(req.Path) + "\n"
	}
	o := page.Options{Base: selfURL(), Actions: realmPath, Scope: scope}
	if in := req.Query.Get("in"); in != "" {
		after := address(in)
		if !graph.ValidAddress(after) {
			return md.H1("Not found") + "No such address: " + ui.Inline(in) + "\n"
		}
		return md.H1("Declared about "+ui.Addr(a)) + page.DeclaredAbout(Reader(), o, a, after)
	}
	return renderAddress(o, a)
}

// realmPath is this realm's module line: the extension generation 1 must
// have registered, and the base of its own links.
const realmPath = "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/gen2/v0"

func selfURL() string { return strings.TrimPrefix(realmPath, "gno.land") }

func renderHome() string {
	out := md.H1("Affinity, generation 2")
	out += "The richer successor. Every edge you declare here is written through to " +
		"generation 1, attributed to you, so everything reading generation 1 sees it at " +
		"once. This realm keeps only what generation 1 lacks: tags on an edge, and a profile.\n\n"

	t := ui.NewTable("state", "rows stored here", "generation 1", "generation 1 rows", "this realm registered there")
	registered := "no"
	if gen1.Extension() == realmPath {
		registered = "yes"
	} else if gen1.Extension() != "" {
		registered = "no, another realm is"
	}
	t.Row(State(), strconv.Itoa(Rows()), gen1.State(), strconv.Itoa(gen1.Rows()), registered)
	out += t.String() + "\n"

	out += md.H2("Read it from your realm")
	out += md.LanguageCodeBlock("go", `r := gen2.Reader()      // rich.Reader: an affinity.Reader, plus
r.Tags("", from, to)        // the context on an edge
r.Profile(addr)             // a self-description`)
	out += md.H2("Take part")
	out += ui.Action("Declare an affinity, with tags", "Set", "to", "", "scope", "", "weight", "50", "tags", "") +
		" · " + ui.Action("Write my profile", "SetProfile", "interests", "", "bio", "") +
		" · " + ui.Action("Propose a match", "Propose", "to", "", "scope", "") + "\n\n"
	out += "Look somebody up by appending " + md.InlineCode(":<address>") + " to this page.\n"
	return out
}

// renderAddress is the page package's layout with this realm's two sections
// in their own places: the profile right under the header, and the declared
// edges with their tags where the plain page lists them without.
func renderAddress(o page.Options, a address) string {
	r := joined()
	return page.Header(r, o, a) + renderProfile(r, a) + page.People(r, o, a) +
		page.Suggested(r, o, a) + page.Matches(r, o, a) + renderDeclared(r, o, a) +
		md.H2("Declared about them") + page.DeclaredAbout(r, o, a, "")
}

// untrusted-render: interests are checked against [a-z0-9-] by graph.ParseWords at write time; the bio goes through ui.Inline
func renderProfile(r graph.Rich, a address) string {
	p, ok := r.Profile(a)
	if !ok {
		return ""
	}
	out := md.H2("Profile")
	if len(p.Interests) > 0 {
		words := make([]string, 0, len(p.Interests))
		for _, w := range p.Interests {
			words = append(words, md.InlineCode(w))
		}
		out += "Interests: " + strings.Join(words, " ") + "\n\n"
	}
	if p.Bio != "" {
		out += md.Blockquote(ui.Inline(p.Bio))
	}
	return out
}

// renderDeclared is the plain page's Declared table plus the tags.
// untrusted-render: tags are checked against [a-z0-9-] by graph.ParseWords at write time
func renderDeclared(r graph.Rich, o page.Options, a address) string {
	t := ui.NewTable("for", "weight", "mutual", "tags")
	for _, e := range r.OutTagged(o.Scope, a, page.Rows) {
		tags := make([]string, 0, len(e.Tags))
		for _, tg := range e.Tags {
			tags = append(tags, md.InlineCode(tg))
		}
		t.Row(page.Link(o, e.To), strconv.Itoa(e.Weight), strconv.Itoa(r.Mutual(o.Scope, a, e.To)),
			strings.Join(tags, " "))
	}
	return md.H2("Declared") + t.OrEmpty("Nothing declared.") + "\n"
}
