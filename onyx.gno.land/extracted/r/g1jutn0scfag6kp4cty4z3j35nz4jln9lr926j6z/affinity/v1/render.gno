package affinity

import (
	"strconv"

	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v0"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/realmpath/v0"
)

// PageRows is how many rows each table on an address page shows.
const PageRows = 10

// Render routes two views: the home page, and one address's page at
// ":<address>", optionally "?scope=<scope>".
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
	return RenderAddress(Reader(), scope, a)
}

func orNone(s string) string {
	if s == "" {
		return "none"
	}
	return md.InlineCode(ui.Inline(s))
}

func renderHome() string {
	out := md.H1("Affinity, generation 1")
	out += "A web of affinity, not trust. People declare how they feel about each " +
		"other, from -100 to 100, and only what is mutual counts: a one-sided " +
		"crush moves nothing, a negative weight keeps somebody away.\n\n"

	t := ui.NewTable("state", "rows stored", "snapshots", "successor", "heir")
	t.Row(g.State().String(), strconv.Itoa(g.LocalSize()), strconv.Itoa(g.Snapshots()),
		orNone(extension), orNone(g.Heir()))
	out += t.String() + "\n"

	out += md.H2("Read it from your realm")
	out += md.LanguageCodeBlock("go", `r := affinity.Reader() // affinity.Reader, read-only
r.Suggest("", addr, 5)   // people addr may like
r.Matches("", addr)      // addr's matches`)
	out += md.H2("Build on it")
	out += md.BulletList([]string{
		md.Bold("Follow") + ": attach your own graph to `Reader()` with a scope prefix; you inherit every edge as it is written.",
		md.Bold("Snapshot") + ": `Snapshot()` pins the graph, `SnapshotReader(id)` reads the pin.",
		md.Bold("Extend") + ": a successor registered by the owner writes base edges here for its users, and adds what this generation lacks.",
	})
	out += md.H2("Take part")
	out += ui.Action("Declare an affinity", "Set", "to", "", "scope", "", "weight", "50") +
		" · " + ui.Action("Propose a match", "Propose", "to", "", "scope", "") +
		" · " + ui.Action("Refresh my cluster", "Refresh", "scope", "") + "\n\n"
	out += "Look somebody up by appending " + md.InlineCode(":<address>") + " to this page, and " +
		md.InlineCode("?scope=<scope>") + " for a scope other than the global one.\n"
	return out
}

// RenderAddress is one address's page, for any Reader: this realm renders its
// own, and a realm attached to it can reuse the layout over its own graph.
func RenderAddress(r abi.Reader, scope string, a address) string {
	scopeName := "global"
	if scope != "" {
		scopeName = scope
	}
	out := md.H1("Affinity of " + ui.Addr(a))
	out += "Scope " + md.InlineCode(ui.Inline(scopeName)) + " · cluster " + ui.Addr(r.Cluster(scope, a)) + "\n\n"

	out += md.H2("People you may like")
	sug := ui.NewTable("who", "score", "via mutual friends")
	for _, s := range r.Suggest(scope, a, PageRows) {
		sug.Row(ui.Addr(s.Addr), strconv.Itoa(s.Score), strconv.Itoa(s.Via))
	}
	out += sug.OrEmpty("Nobody yet: suggestions come from mutual ties, two hops out.") + "\n"

	out += md.H2("Matches")
	mt := ui.NewTable("with", "mutual affinity")
	for _, m := range r.Matches(scope, a) {
		mt.Row(ui.Addr(m.Addr), strconv.Itoa(m.Score))
	}
	out += mt.OrEmpty("No match yet. Propose to somebody you share a mutual affinity with.") + "\n"

	out += md.H2("Declared")
	dt := ui.NewTable("for", "weight", "mutual", "since block")
	for _, e := range r.Out(scope, a, PageRows) {
		dt.Row(ui.Addr(e.To), strconv.Itoa(e.Weight), strconv.Itoa(r.Mutual(scope, a, e.To)),
			strconv.FormatInt(e.Height, 10))
	}
	out += dt.OrEmpty("Nothing declared.") + "\n"

	out += md.H2("Declared about them")
	it := ui.NewTable("by", "weight")
	for _, e := range r.In(scope, a, PageRows) {
		it.Row(ui.Addr(e.From), strconv.Itoa(e.Weight))
	}
	out += it.OrEmpty("Nobody has declared anything about them.") + "\n"
	return out
}

// view is compiled against the ABI so a drift between the two fails here.
var _ abi.Reader = graph.View{}
