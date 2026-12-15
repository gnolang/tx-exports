package kini

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nym-kiniapp001/claim/v0"
)

const (
	home     = "/r/nym-kiniapp001/kini/v0"
	pageSize = 10
)

var router = newRouter()

func newRouter() *mux.Router {
	r := mux.NewRouter()
	r.HandleFunc("", renderHome)
	r.HandleFunc("a/{id}", renderArticle)
	r.HandleFunc("a/{id}/edit", renderEdit)
	r.HandleFunc("f", renderFacts)
	r.HandleFunc("f/{id}", renderFact)
	r.HandleFunc("new", renderNew)
	r.HandleFunc("docs", renderDocs)
	r.HandleFunc("json", renderIndexJSON)
	r.HandleFunc("json/{id}", renderArticleJSON)
	return r
}

// Render serves the pages of Kini. See newRouter for the paths.
func Render(path string) string { return router.Render(path) }

func renderHome(w *mux.ResponseWriter, req *mux.Request) {
	w.Write("# Kini\n\n**Articles that know when they stop being true.**\n\n")
	w.Write("Each claim below is tied to live data on gno.land. When the data changes, the claim changes with it. Nobody has to edit the article.\n\n")
	w.Write(button("Write an article", home+":new", "") + button("Browse facts", home+":f", "outline") + button("How it works", home+":docs", "outline") + "\n\n")

	if len(recent) > 0 {
		w.Write("## What just changed\n\n")
		for _, id := range recent {
			f := factsByID.Get(idKey(id)).(*fact)
			w.Write("- " + f.link() + " went from " + bold(f.previous()) + " to " + bold(f.value()) + " at block " + num(f.changed()) + "\n")
		}
		w.Write("\n")
	}

	w.Write("## Articles\n\n")
	if articles.Size() == 0 {
		w.Write("Nothing here yet. Be the first to write one.\n")
		return
	}
	page := pageOf(req)
	articles.ReverseIterateByOffset((page-1)*pageSize, pageSize, func(_ string, v any) bool {
		a := v.(*article)
		w.Write("### " + a.link() + "\n\n" + a.summary() + "\n\n")
		return false
	})
	w.Write(pager(home+":", page, articles.Size()))
}

func renderArticle(w *mux.ResponseWriter, req *mux.Request) {
	a := articleFrom(w, req)
	if a == nil {
		return
	}
	w.Write("# " + sanitize.InlineText(a.title) + "\n\n")
	w.Write("By " + a.author.String() + " · revision " + itoa(a.revision) + " · block " + num(a.height) + " · " + a.summary() + "\n\n")
	w.Write(sanitize.Block(a.body))
	if len(a.claims) > 0 {
		w.Write("## Claims\n\n")
	}
	for _, s := range a.claims {
		w.Write(s.render())
	}
	w.Write("---\n\n" + button("Edit", home+":a/"+itoa(a.id)+"/edit", "outline") + button("All articles", home, "outline") + "\n")
}

func (s statement) render() string {
	st := s.status()
	kind := map[claim.Status]string{claim.True: "SUCCESS", claim.False: "CAUTION", claim.Stale: "WARNING", claim.NoData: "NOTE"}[st]
	out := "> [!" + kind + "] " + st.String() + ": " + sanitize.InlineText(s.text) + "\n"
	out += "> Holds while " + s.fact.link() + " is " + opWords[s.op] + bold(s.want) + ".\n>\n"

	f := s.fact
	if !f.reported() {
		return out + "> The realm has not reported " + code(f.key) + " yet.\n\n"
	}
	out += "> Now " + bold(f.value()) + ", reported at block " + num(f.height)
	if st == claim.Stale {
		source, _, _ := strings.Cut(f.key, ":")
		out += ". This claim only trusts reports up to " + num(s.maxAge) + " blocks old. [Ask the source for a new one](" + strings.TrimPrefix(source, "gno.land") + ")"
	}
	return out + ".\n\n"
}

var opWords = map[string]string{claim.Is: "", claim.IsNot: "not ", claim.AtLeast: "at least ", claim.AtMost: "at most "}

func renderEdit(w *mux.ResponseWriter, req *mux.Request) {
	a := articleFrom(w, req)
	if a == nil {
		return
	}
	id := itoa(a.id)
	w.Write("# Edit: " + sanitize.InlineText(a.title) + "\n\nOnly the author, " + a.author.String() + ", can save changes.\n\n")
	w.Write("## Add a claim\n\n")
	w.Write("<gno-form exec=\"AddClaim\">\n")
	w.Write(input("id", "Article", id, true))
	w.Write(input("text", "The claim, in plain words", "", false))
	w.Write(input("fact", "Fact, for example gno.land/r/name/realm:fact-name", "", false))
	for _, op := range []string{claim.Is, claim.IsNot, claim.AtLeast, claim.AtMost} {
		w.Write("<gno-select name=\"op\" value=\"" + op + "\" />\n")
	}
	w.Write(input("want", "Expected value", "", false))
	w.Write(input("maxAge", "Goes stale after this many blocks (0 = never)", "0", false))
	w.Write("</gno-form>\n\n")

	if len(a.claims) > 0 {
		w.Write("## Remove a claim\n\n")
		for _, s := range a.claims {
			w.Write("- " + sanitize.InlineText(s.text) + " [remove](" + txlink.Call("RemoveClaim", "id", id, "number", itoa(s.n)) + ")\n")
		}
		w.Write("\n")
	}

	w.Write("## Change the text\n\n<gno-form exec=\"Edit\">\n")
	w.Write(input("id", "Article", id, true))
	w.Write(input("title", "Title", a.title, false))
	w.Write("<gno-textarea name=\"body\" placeholder=\"Body (Markdown)\" rows=\"10\" value=\"" + attrLines(a.body) + "\" />\n</gno-form>\n")
}

func renderNew(w *mux.ResponseWriter, _ *mux.Request) {
	w.Write("# Write an article\n\nPublish the text first. Then open the article and choose Edit to add claims.\n\n")
	w.Write("<gno-form exec=\"Publish\">\n" + input("title", "Title", "", false))
	w.Write("<gno-textarea name=\"body\" placeholder=\"Body (Markdown)\" rows=\"10\" />\n</gno-form>\n")
}

func renderFacts(w *mux.ResponseWriter, req *mux.Request) {
	w.Write("# Facts\n\nValues reported by realms. Copy a key to use it in a claim.\n\n")
	if facts.Size() == 0 {
		w.Write("No realm has reported anything yet.\n")
		return
	}
	page := pageOf(req)
	w.Write("| Fact | Value | Reported at block | Key |\n|---|---|---|---|\n")
	factsByID.ReverseIterateByOffset((page-1)*pageSize, pageSize, func(_ string, v any) bool {
		f := v.(*fact)
		value := "not reported yet"
		if f.reported() {
			value = sanitize.TableCell(f.value())
		}
		w.Write("| " + f.link() + " | " + value + " | " + num(f.height) + " | " + code(f.key) + " |\n")
		return false
	})
	w.Write("\n" + pager(home+":f", page, facts.Size()))
}

func renderFact(w *mux.ResponseWriter, req *mux.Request) {
	f, ok := factsByID.Get(idKey(atoi(req.GetVar("id")))).(*fact)
	if !ok {
		notFound(w, "fact")
		return
	}
	source, name, _ := strings.Cut(f.key, ":")
	path := strings.TrimPrefix(source, "gno.land")
	w.Write("# " + sanitize.InlineText(name) + "\n\nKey: " + code(f.key) + "\n\n")
	if !f.reported() {
		w.Write("A claim refers to this fact, but [" + sanitize.InlineText(source) + "](" + path + ") has not reported it yet.\n\n")
		w.Write(f.citations())
		return
	}
	w.Write("Now " + bold(f.value()) + ", last reported at block " + num(f.height) + ".\n\n")
	w.Write("Reported by [" + sanitize.InlineText(source) + "](" + path + "). Kini proves which realm said this, not that it is right: [read its code](" + path + "$source).\n\n")

	w.Write("## Changes\n\n```mermaid\ntimeline\n")
	for _, c := range f.history {
		w.Write("block " + num(c.height) + " : " + label(c.value) + "\n")
	}
	w.Write("```\n\n")

	w.Write(f.citations())
}

// citations lists the articles that depend on f, newest first.
func (f *fact) citations() string {
	if len(f.citedBy) == 0 {
		return ""
	}
	out, seen := "## Articles that depend on it\n\n", map[int]bool{}
	// ponytail: newest 50 only; page this if a fact ever gets more citations.
	for i := len(f.citedBy) - 1; i >= 0 && len(seen) < 50; i-- {
		if id := f.citedBy[i]; !seen[id] {
			seen[id] = true
			out += "- " + getArticle(id).link() + "\n"
		}
	}
	return out
}

func renderDocs(w *mux.ResponseWriter, _ *mux.Request) {
	w.Write(`# How Kini works

1. A realm reports a fact, such as the price of a coffee.
2. An author writes a claim about it, such as "A coffee costs 25000".
3. Kini compares the two every time someone opens the article.

| Status | Meaning |
|---|---|
| TRUE | The latest report is fresh and matches the claim |
| NO LONGER TRUE | The latest report is fresh and does not match |
| STALE | The latest report is older than the claim allows |
| NO DATA | Nothing was reported, or a number was needed and there is none |

## Report a fact from your realm

Add one line where your value changes. The claims follow in the same transaction.

` + "```go\n" + `import "gno.land/r/nym-kiniapp001/kini/v0"

func SetPrice(cur realm, price int) {
	// ... your own checks and state ...
	kini.Record(cross(cur), "coffee-price", strconv.Itoa(price))
}
` + "```\n" + `
The fact is stored under your realm path. No wallet and no other realm can write it. Record never panics: it returns false and changes nothing if it refuses.

## Use a claim in your realm

` + "```go\n" + `if kini.Status(1, 2) != "TRUE" {
	panic("the documented assumption no longer holds")
}
` + "```\n" + `
## Read it from a program

Render the paths ` + "`json`" + ` and ` + "`json/1`" + ` with vm/qrender.

## What Kini does not do

- It proves which realm reported a value, not that the realm is honest. Read the source code behind a fact before you trust it.
- It knows nothing about the world outside gno.land unless a realm reports it.
- A fact is only as fresh as its last report. Set a maximum age on claims that need one.
`)
}

func (a *article) link() string {
	return "[" + sanitize.InlineText(a.title) + "](" + home + ":a/" + itoa(a.id) + ")"
}

// summary counts the claims by status, worst first.
func (a *article) summary() string {
	if len(a.claims) == 0 {
		return "no claims yet"
	}
	count := map[claim.Status]int{}
	for _, s := range a.claims {
		count[s.status()]++
	}
	var parts []string
	for _, st := range []claim.Status{claim.False, claim.Stale, claim.NoData, claim.True} {
		if count[st] > 0 {
			parts = append(parts, "**"+itoa(count[st])+" "+strings.ToLower(st.String())+"**")
		}
	}
	return strings.Join(parts, ", ")
}

func (f *fact) link() string {
	_, name, _ := strings.Cut(f.key, ":")
	return "[" + sanitize.InlineText(name) + "](" + home + ":f/" + itoa(f.id) + ")"
}

func (f *fact) changed() int64 { return f.history[len(f.history)-1].height }

func (f *fact) previous() string {
	if len(f.history) < 2 {
		return "nothing"
	}
	return f.history[len(f.history)-2].value
}

func articleFrom(w *mux.ResponseWriter, req *mux.Request) *article {
	a := getArticle(atoi(req.GetVar("id")))
	if a == nil {
		notFound(w, "article")
	}
	return a
}

func notFound(w *mux.ResponseWriter, what string) {
	w.Write("# Not found\n\nThere is no such " + what + ". [Back to Kini](" + home + ")\n")
}

func pageOf(req *mux.Request) int {
	if n := atoi(req.Query.Get("page")); n > 1 {
		return n
	}
	return 1
}

func pager(base string, page, total int) string {
	out := ""
	if page > 1 {
		out += "[Newer](" + base + "?page=" + itoa(page-1) + ") "
	}
	if page*pageSize < total {
		out += "[Older](" + base + "?page=" + itoa(page+1) + ")"
	}
	return out + "\n"
}

func button(text, href, variant string) string {
	if variant != "" {
		variant = ` variant="` + variant + `"`
	}
	return `<gno-button href="` + href + `" label="` + text + `"` + variant + " />\n"
}

func input(name, hint, value string, readonly bool) string {
	out := `<gno-input name="` + name + `" placeholder="` + hint + `"`
	if value != "" {
		out += ` value="` + sanitize.HTMLEscape(value) + `"`
	}
	if readonly {
		out += ` readonly="true"`
	}
	return out + " />\n"
}

// attrLines escapes text for a textarea value, where \n stands for a new line.
func attrLines(s string) string {
	lines := strings.Split(strings.ReplaceAll(s, "\r\n", "\n"), "\n")
	for i, l := range lines {
		lines[i] = sanitize.HTMLEscape(l)
	}
	return strings.Join(lines, `\n`)
}

// label keeps a value from being read as Mermaid syntax.
func label(s string) string {
	out := strings.Map(func(r rune) rune {
		if strings.ContainsRune("#:;`<>{}|\\", r) {
			return ' '
		}
		return r
	}, s)
	if strings.TrimSpace(out) == "" {
		return "?"
	}
	return out
}

func bold(s string) string { return "**" + sanitize.InlineText(s) + "**" }

// code is for validated keys and paths only.
func code(s string) string { return "`" + s + "`" }

func itoa(n int) string { return strconv.Itoa(n) }

func num(n int64) string { return strconv.FormatInt(n, 10) }

func atoi(s string) int {
	n, err := strconv.Atoi(s)
	if err != nil || n < 0 {
		return 0
	}
	return n
}

func renderIndexJSON(w *mux.ResponseWriter, _ *mux.Request) {
	w.Write(`{"height":` + num(runtime.ChainHeight()) + `,"articles":[`)
	first := true
	// ponytail: newest 50 only; add ?page= when a reader needs more.
	articles.ReverseIterateByOffset(0, 50, func(_ string, v any) bool {
		if !first {
			w.Write(",")
		}
		first = false
		w.Write(v.(*article).json(false))
		return false
	})
	w.Write("]}")
}

func renderArticleJSON(w *mux.ResponseWriter, req *mux.Request) {
	a := getArticle(atoi(req.GetVar("id")))
	if a == nil {
		w.Write("null")
		return
	}
	w.Write(a.json(true))
}

func (a *article) json(full bool) string {
	out := `{"id":` + itoa(a.id) + `,"title":` + quote(a.title) + `,"author":` + quote(a.author.String()) +
		`,"revision":` + itoa(a.revision) + `,"height":` + num(a.height)
	if full {
		out += `,"body":` + quote(a.body)
	}
	out += `,"claims":[`
	for i, s := range a.claims {
		if i > 0 {
			out += ","
		}
		out += `{"n":` + itoa(s.n) + `,"text":` + quote(s.text) + `,"status":` + quote(s.status().String()) +
			`,"fact":` + quote(s.fact.key) + `,"op":` + quote(s.op) + `,"want":` + quote(s.want) + `,"maxAge":` + num(s.maxAge)
		if f := s.fact; f.reported() {
			out += `,"now":` + quote(f.value()) + `,"reported":` + num(f.height) + `,"factID":` + itoa(f.id)
		}
		out += "}"
	}
	return out + "]}"
}

// quote returns s as a JSON string.
func quote(s string) string {
	const hex = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s { // ranging replaces invalid UTF-8 with U+FFFD
		switch {
		case r == '"' || r == '\\':
			b.WriteByte('\\')
			b.WriteRune(r)
		case r == '\n':
			b.WriteString(`\n`)
		case r < ' ':
			b.WriteString(`\u00`)
			b.WriteByte(hex[r>>4])
			b.WriteByte(hex[r&15])
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}
