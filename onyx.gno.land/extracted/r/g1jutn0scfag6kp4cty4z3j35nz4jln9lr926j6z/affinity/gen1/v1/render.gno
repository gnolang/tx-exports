package gen1

import (
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v2"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/page/v1"
	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/realmpath/v0"
)

// Render routes two views: the home page, and one address's page at
// ":<address>", optionally "?scope=<scope>". The address page is the page
// package's layout, which any realm reading this graph can reuse.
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
	return page.Address(Reader(), o, a)
}

// realmPath is this realm's module line. tools/onyxbundle rewrites it with
// every other quoted path when the realm is published under another
// namespace.
const realmPath = "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/gen1/v1"

// selfURL is this realm's gnoweb path.
func selfURL() string { return strings.TrimPrefix(realmPath, "gno.land") }

// orNone shows a realm path an owner registered, or "none".
func orNone(s string) string {
	if s == "" {
		return "none"
	}
	return md.InlineCode(s)
}

func renderHome() string {
	out := md.H1("Affinity, generation 1")
	out += "A web of affinity, not trust. People declare how they feel about each " +
		"other, from -100 to 100, and only what is mutual counts: a one-sided " +
		"crush moves nothing, a negative weight keeps somebody away.\n\n"

	t := ui.NewTable("state", "rows stored", "successor", "heir")
	t.Row(g.State().String(), strconv.Itoa(g.LocalSize()), orNone(extension), orNone(g.Heir()))
	out += t.String() + "\n"

	out += md.H2("Take part")
	out += ui.Action("Declare an affinity", "Set", "to", "", "scope", "", "weight", "50") +
		" · " + ui.Action("Propose a match", "Propose", "to", "", "scope", "") +
		" · " + ui.Action("Refresh my cluster", "Refresh", "scope", "") + "\n\n"
	out += "Then open your own page: append " + md.InlineCode(":<your address>") +
		" to this one, and " + md.InlineCode("?scope=<scope>") + " for a scope other than the global one.\n\n"

	out += md.H2("Keep it private")
	out += "A commitment names nobody: publish an X25519 key, derive the pair key with theirs, " +
		"commit " + md.InlineCode("graph.CommitTag(scope, you, them, weight, dir)") +
		". The one person who can read it is the one it is for; when they answer it with Reveal, " +
		"both edges appear. Everyone sees that you committed, nobody else can tell toward whom. " +
		"Compute everything locally, never through a node.\n\n"
	out += ui.Action("Publish my key", "SetPublicKey", "key", "") +
		" · " + ui.Action("Commit", "Commit", "scope", "", "tag", "") +
		" · " + ui.Action("Answer a commitment", "Reveal", "scope", "", "to", "", "dir", "", "theirWeight", "", "myWeight", "", "myTag", "") + "\n\n"

	out += md.H2("Read it from your realm")
	out += md.LanguageCodeBlock("go", `r := gen1.Reader() // affinity.Reader, read-only
r.Suggest("", addr, 5)   // people addr may like
r.Matches("", addr, 0)   // addr's matches`)
	out += md.H2("Build on it")
	out += md.BulletList([]string{
		md.Bold("Follow") + ": `graph.NewChild(\"yours:\", gen1.Reader(), graph.Options{})` reads every other scope live from here and owns yours.",
		md.Bold("Extend") + ": a successor registered by the owner writes base edges here for its users, and adds what this generation lacks.",
	})
	return out
}

// view is compiled against the ABI so a drift between the two fails here.
var _ abi.Reader = graph.View{}
