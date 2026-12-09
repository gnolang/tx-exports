package affinity

import (
	"strconv"
	"strings"

	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/realmpath/v0"
	v1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
)

// Render routes the home page and ":<address>[?scope=<scope>]".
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
	if !a.IsValid() {
		return md.H1("Not found") + "No such address: " + ui.Inline(req.Path) + "\n"
	}
	return renderAddress(scope, a)
}

func renderHome() string {
	out := md.H1("Affinity, generation 2")
	out += "The richer successor. Every edge you declare here is written through to " +
		"generation 1, attributed to you, so everything reading generation 1 sees it at " +
		"once. This realm keeps only what generation 1 lacks: tags on an edge, and a profile.\n\n"

	t := ui.NewTable("rows stored here", "generation 1", "generation 1 rows", "this realm registered there")
	registered := "no"
	if v1.Extension() != "" {
		registered = "yes"
	}
	t.Row(strconv.Itoa(Rows()), v1.State(), strconv.Itoa(v1.Rows()), registered)
	out += t.String() + "\n"

	out += md.H2("Read it from your realm")
	out += md.LanguageCodeBlock("go", `r := affinity.Reader()      // affinity.Rich: a Reader, plus
r.Tags("", from, to)        // the context on an edge
r.Profile(addr)             // a self-description`)
	out += md.H2("Take part")
	out += ui.Action("Declare an affinity, with tags", "Set", "to", "", "scope", "", "weight", "50", "tags", "") +
		" · " + ui.Action("Write my profile", "SetProfile", "interests", "", "bio", "") +
		" · " + ui.Action("Propose a match", "Propose", "to", "", "scope", "") + "\n\n"
	out += "Look somebody up by appending " + md.InlineCode(":<address>") + " to this page.\n"
	return out
}

func renderAddress(scope string, a address) string {
	r := rich()
	out := ""
	if p, ok := r.Profile(a); ok {
		out += md.H2("Profile")
		if len(p.Interests) > 0 {
			words := make([]string, 0, len(p.Interests))
			for _, w := range p.Interests {
				words = append(words, md.InlineCode(ui.Inline(w)))
			}
			out += "Interests: " + strings.Join(words, " ") + "\n\n"
		}
		if p.Bio != "" {
			out += md.Blockquote(ui.Inline(p.Bio))
		}
	}
	out += md.H2("Declared, with context")
	t := ui.NewTable("for", "weight", "tags")
	for _, e := range r.OutTagged(scope, a, v1.PageRows) {
		tags := make([]string, 0, len(e.Tags))
		for _, tg := range e.Tags {
			tags = append(tags, md.InlineCode(ui.Inline(tg)))
		}
		t.Row(ui.Addr(e.To), strconv.Itoa(e.Weight), strings.Join(tags, " "))
	}
	out += t.OrEmpty("Nothing declared.") + "\n"
	return v1.RenderAddress(r, scope, a) + "\n" + out
}
