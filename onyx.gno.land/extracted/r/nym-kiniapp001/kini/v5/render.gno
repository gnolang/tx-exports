package kini

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nym-kiniapp001/claim/v5"
)

const (
	home     = "/r/nym-kiniapp001/kini/v5"
	pageSize = 10
	jsonSize = 20 // articles on a page of JSON
)

var router = newRouter()

func newRouter() *mux.Router {
	r := mux.NewRouter()
	r.HandleFunc("", renderHome)
	r.HandleFunc("all", renderAll)
	r.HandleFunc("a/{id}", renderArticle)
	r.HandleFunc("a/{id}/edit", renderEdit)
	r.HandleFunc("f", renderFacts)
	r.HandleFunc("f/{id}", renderFact)
	r.HandleFunc("new", renderNew)
	r.HandleFunc("docs", renderDocs)
	r.HandleFunc("json", renderIndexJSON)
	r.HandleFunc("json/f", renderFactsJSON)
	r.HandleFunc("json/f/{id}", renderFactJSON)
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
			w.Write("- " + f.link() + " went from " + bold(f.previous()) + " to " + bold(f.value()) + " at block " + num(f.last().height) + reason(f.last().note) + "\n")
		}
		w.Write("\n")
	}

	m := newMemo()
	if len(picks) > 0 {
		w.Write("## Picked\n\n")
		for _, id := range picks {
			a := getArticle(id)
			w.Write("### " + a.link() + "\n\n" + a.summary(m, 0) + "\n\n")
		}
	}

	w.Write("## Latest articles\n\n")
	writeArticles(w, m, home+":", pageOf(req), true)
	w.Write("\n[All articles, also those that claim nothing](" + home + ":all)\n")
}

func renderAll(w *mux.ResponseWriter, req *mux.Request) {
	w.Write("# All articles\n\n")
	writeArticles(w, newMemo(), home+":all", pageOf(req), false)
}

// writeArticles lists a page of articles. With checked, it passes over those
// without a claim, so such a page can be shorter.
func writeArticles(w *mux.ResponseWriter, m *memo, base string, page int, checked bool) {
	if articles.Size() == 0 {
		w.Write("Nothing here yet. Be the first to write one.\n")
		return
	}
	articles.ReverseIterateByOffset((page-1)*pageSize, pageSize, func(_ string, v any) bool {
		if a := v.(*article); !checked || len(a.claims) > 0 {
			w.Write("### " + a.link() + "\n\n" + a.summary(m, 0) + "\n\n")
		}
		return false
	})
	w.Write(pager(base, page, articles.Size()))
}

func renderArticle(w *mux.ResponseWriter, req *mux.Request) {
	a := articleFrom(w, req)
	if a == nil {
		return
	}
	url := home + ":a/" + itoa(a.id)
	m, at := newMemo(), int64(atoi(req.Query.Get("at")))
	w.Write("# " + sanitize.InlineText(a.title) + "\n\n")
	if at > 0 {
		w.Write("> [!INFO] This is how the claims stood at block " + num(at) + "\n> The text is today's, and maximum ages are ignored. [Back to now](" + url + ")\n\n")
	}
	by := a.author.String()
	for i, e := range a.editors {
		by += map[bool]string{true: " with ", false: ", "}[i == 0] + e.String()
	}
	w.Write("By " + by + " · revision " + itoa(a.revision) + " · block " + num(a.height) + " · " + a.summary(m, at) + "\n\n")
	w.Write(a.strike(m, sanitize.Block(a.live(m, at)), at))
	if len(a.claims) > 0 {
		w.Write("## Claims\n\n")
	}
	for _, s := range a.claims {
		w.Write(s.render(m, a.id, at))
	}
	if changed := a.lastChange(m); at == 0 && changed > 1 {
		w.Write("[See the claims before the last change](" + url + "?at=" + num(changed-1) + ")\n\n")
	}
	w.Write("---\n\n" + button("Edit", home+":a/"+itoa(a.id)+"/edit", "outline") + button("All articles", home, "outline") + "\n")
}

// live is the text with every {{fact key}} replaced by the value of that fact,
// at a block or, for 0, now. Values are escaped, because any realm can report
// anything. Keys that are not valid stay as they are.
func (a *article) live(m *memo, at int64) string {
	out, rest := "", a.body
	for i := 0; i < maxLive; i++ {
		before, after, _ := strings.Cut(rest, "{{")
		key, tail, ok := strings.Cut(after, "}}")
		if !ok {
			break
		}
		out += before
		if !validKey(key) {
			out += "{{" // look again right after it, in case a real one is inside
			rest = after
			continue
		}
		rest = tail
		f, _ := facts.Get(key).(*fact)
		if f == nil {
			out += "(not reported yet)"
		} else if c, ok := m.changeAt(f, at); ok {
			out += "[" + sanitize.InlineText(c.value) + "](" + home + ":f/" + itoa(f.id) + ")"
		} else {
			out += "(not reported yet)"
		}
	}
	return out + rest
}

// strike goes through the finished text and strikes out every paragraph that
// cites a claim, as in [claim 2], while that claim is not TRUE, and says why.
// Sanitizing has escaped the brackets by now, and turned everything but blocks of
// code into plain paragraphs.
func (a *article) strike(m *memo, text string, at int64) string {
	parts, fence := strings.Split(text, "\n\n"), ""
	for i, p := range parts {
		inside, prose := fence != "", ""
		for _, line := range strings.Split(p, "\n") {
			was := fence
			fence = nextFence(line, fence)
			if was == "" && fence == "" {
				prose += line + "\n"
			}
		}
		why := a.broken(m, prose, at)
		switch {
		case why == "":
		case inside: // the code ends in this part, so the warning goes under it
			parts[i] = p + "\n\n> [!CAUTION] The text above rests on " + why
		case fence != "" || strings.Contains(p, "\n```") || strings.Contains(p, "\n~~~"):
			parts[i] = "> [!CAUTION] The text below rests on " + why + "\n\n" + p
		case strings.Contains(p, "~"): // striking out would end early
			parts[i] = p + "\n\n> [!CAUTION] The paragraph above rests on " + why
		default:
			parts[i] = "~~" + p + "~~\n\n> [!CAUTION] The paragraph above rests on " + why
		}
	}
	return strings.Join(parts, "\n\n")
}

// nextFence returns the fence of the block of code that is open after line, or
// "". fence is the one that is open before it.
func nextFence(line, fence string) string {
	s := strings.TrimLeft(line, " ")
	if len(line)-len(s) > 3 || (!strings.HasPrefix(s, "```") && !strings.HasPrefix(s, "~~~")) {
		return fence
	}
	rest := strings.TrimLeft(s, s[:1])
	marks := s[:len(s)-len(rest)]
	if fence == "" {
		if marks[0] == '`' && strings.Contains(rest, "`") {
			return "" // code within a line
		}
		return marks
	}
	if marks[0] == fence[0] && len(marks) >= len(fence) && strings.TrimSpace(rest) == "" {
		return ""
	}
	return fence
}

// broken names the claims cited in a text that are not TRUE.
func (a *article) broken(m *memo, text string, at int64) string {
	out := ""
	for i, part := range strings.Split(text, `\[claim `) {
		number, _, ok := strings.Cut(part, `\]`)
		n := atoi(number)
		if i == 0 || !ok || n == 0 {
			continue
		}
		ref, is := premise{article: a.id, n: n}, "which was removed"
		if ref.find() != nil {
			st := m.verdict(ref, at)
			if st == claim.True {
				continue
			}
			is = "which is " + st.String()
		}
		if out != "" {
			out += ", and on "
		}
		out += "claim " + ref.String() + ", " + is
	}
	return out
}

// liveJSON lists the facts that the text shows.
func (a *article) liveJSON(m *memo, at int64) string {
	out, rest, seen := "", a.body, map[string]bool{}
	for i := 0; i < maxLive; i++ {
		_, after, _ := strings.Cut(rest, "{{")
		key, _, ok := strings.Cut(after, "}}")
		if !ok {
			break
		}
		rest = after
		f, _ := facts.Get(key).(*fact)
		if f == nil || seen[key] {
			continue
		}
		if c, ok := m.changeAt(f, at); ok {
			seen[key] = true
			if out != "" {
				out += ","
			}
			out += `{"fact":` + quote(key) + `,"value":` + quote(c.value) + `,"factID":` + itoa(f.id) + "}"
		}
	}
	return "[" + out + "]"
}

// lastChange is the block where a fact behind the claims last changed, or 0. A
// first report is not a change.
func (a *article) lastChange(m *memo) int64 {
	out := int64(0)
	for _, s := range a.claims {
		for _, f := range []*fact{s.fact, s.other} {
			if f != nil && len(m.history(f)) > 1 && f.last().height > out {
				out = f.last().height
			}
		}
	}
	return out
}

func (s *statement) render(m *memo, id int, at int64) string {
	self := premise{article: id, n: s.n}
	st := m.verdict(self, at)
	kind := map[claim.Status]string{claim.True: "SUCCESS", claim.False: "CAUTION", claim.Unsupported: "CAUTION", claim.Stale: "WARNING", claim.NoData: "NOTE"}[st]
	out := "> [!" + kind + "] " + st.String() + ": " + sanitize.InlineText(s.text) + "\n"
	number := self.String()
	if s.until != 0 {
		return out + "> Claim " + number + ". Holds until " + bold(s.deadline()) + ".\n\n"
	}
	if s.fact == nil {
		out += "> Conclusion " + number + ". Holds while all of these hold:\n>\n"
		for _, p := range s.restsOn {
			base := p.find()
			if base == nil {
				out += "> - Claim " + p.String() + ", removed by its author\n"
				continue
			}
			out += "> - " + m.verdict(p, at).String() + ": " + p.link(base)
			if p.not {
				out += " (must not hold)"
			}
			out += "\n"
		}
		if root, base := s.rootCause(m, at); st == claim.Unsupported && base != nil {
			out += ">\n> Root cause: " + root.link(base) + " is " + m.verdict(root, at).String() + ".\n"
		}
		return out + "\n"
	}
	want := bold(s.want)
	if s.other != nil {
		want = s.other.link()
	}
	if low, high, ok := claim.Range(s.want); ok && s.op == claim.Within {
		want = bold(low) + " and " + bold(high)
	}
	out += "> Claim " + number + ". Holds while " + s.fact.link() + " is " + opWords[s.op] + want + ".\n>\n"
	if at != 0 {
		return out + "\n"
	}

	f := s.fact
	for _, f := range []*fact{s.fact, s.other} {
		if f != nil && !f.reported() {
			return out + "> The realm has not reported " + code(f.key) + " yet.\n\n"
		}
	}
	out += "> Now " + bold(f.value()) + reason(f.last().note) + ", reported at block " + num(f.height)
	if s.other != nil {
		out += ", against " + bold(s.other.value()) + ", reported at block " + num(s.other.height)
	}
	if left := s.left(); left > 0 {
		out += ". This goes stale in " + num(left) + " blocks"
	}
	if st == claim.Stale {
		source, _, _ := strings.Cut(f.key, ":")
		out += ". This claim only trusts reports up to " + num(s.maxAge) + " blocks old. [Ask the source for a new one](" + strings.TrimPrefix(source, "gno.land") + ")"
	}
	out += ".\n"
	since := m.since(self, s)
	switch {
	case st == claim.True && since == s.added:
		out += ">\n> True since block " + num(since) + ", when the claim was added.\n"
	case st == claim.True:
		out += ">\n> True since block " + num(since) + ".\n"
	case st == claim.False && since > s.added:
		out += ">\n> It stopped being true at block " + num(since) + ", " + num(since-s.added) + " blocks after the claim was added.\n"
	}
	return out + "\n"
}

// rootCause follows a conclusion that rests on broken conclusions down to the
// claim that broke. It returns nothing if that claim is already in plain sight.
func (s *statement) rootCause(m *memo, at int64) (premise, *statement) {
	for depth := 0; ; depth++ {
		var broken premise
		for _, p := range s.restsOn {
			if st := m.premise(p, at); st == claim.False || st == claim.Unsupported {
				broken = p
				break
			}
		}
		base := broken.find()
		if base == nil {
			return premise{}, nil
		}
		if broken.not || len(base.restsOn) == 0 {
			if depth == 0 {
				base = nil
			}
			return broken, base
		}
		s = base
	}
}

func (s *statement) deadline() string { return time.Unix(s.until, 0).UTC().Format(time.RFC3339) }

func (p premise) link(s *statement) string {
	return "[" + sanitize.InlineText(s.text) + "](" + home + ":a/" + itoa(p.article) + ")"
}

var opWords = map[string]string{claim.Is: "", claim.IsNot: "not ", claim.AtLeast: "at least ", claim.AtMost: "at most ", claim.Within: "between "}

func renderEdit(w *mux.ResponseWriter, req *mux.Request) {
	a := articleFrom(w, req)
	if a == nil {
		return
	}
	id := itoa(a.id)
	w.Write("# Edit: " + sanitize.InlineText(a.title) + "\n\nOnly the author, " + a.author.String() + ", can save changes.\n\n")
	w.Write("## Add a claim\n\n")
	w.Write("<gno-form exec=\"AddClaim\">\n")
	w.Write(input("id", "Article", id, true) + claimInputs("", "") + "</gno-form>\n\n")

	w.Write("## Add a conclusion\n\nA conclusion holds only while the claims it rests on hold. They can be anyone's. Each claim shows its number, such as 1.2. Write !1.2 if that claim must not hold.\n\n")
	w.Write("<gno-form exec=\"AddConclusion\">\n" + input("id", "Article", id, true))
	w.Write(input("text", "The conclusion, in plain words", "", false))
	w.Write(input("restsOn", "Rests on, for example 1.2, 3.1", "", false) + "</gno-form>\n\n")

	w.Write("## Add a deadline\n\n<gno-form exec=\"AddDeadline\">\n" + input("id", "Article", id, true))
	w.Write(input("text", "What is true until then", "", false))
	w.Write(input("until", "Until, for example 2026-12-31T23:59:59Z", "", false) + "</gno-form>\n\n")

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

func claimInputs(fact, want string) string {
	out := input("text", "The claim, in plain words", "", false)
	out += input("fact", "Fact, for example gno.land/r/name/realm:fact-name", fact, false)
	for _, op := range []string{claim.Is, claim.IsNot, claim.AtLeast, claim.AtMost, claim.Within} {
		out += "<gno-select name=\"op\" value=\"" + op + "\" />\n"
	}
	out += input("want", "Expected value, another fact, or a range such as 98..102", want, false)
	return out + input("maxAge", "Goes stale after this many blocks (0 = never)", "0", false)
}

func renderNew(w *mux.ResponseWriter, req *mux.Request) {
	key, value := "", ""
	if f, ok := factsByID.Get(idKey(atoi(req.Query.Get("fact")))).(*fact); ok {
		key = f.key
		if f.reported() {
			value = f.value()
		}
	}
	w.Write("# Write an article\n\nStart with the text and one claim. Pick a fact from [the list](" + home + ":f) and copy its key. You can add more claims later with Edit.\n\n")
	w.Write("<gno-form exec=\"PublishWithClaim\">\n" + input("title", "Title", "", false))
	w.Write("<gno-textarea name=\"body\" placeholder=\"Body (Markdown). {{fact key}} shows a live value\" rows=\"10\" />\n" + claimInputs(key, value) + "</gno-form>\n")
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
	w.Write(button("Write a claim about this", home+":new?fact="+itoa(f.id), "") + "\n")
	if !f.reported() {
		w.Write("A claim refers to this fact, but [" + sanitize.InlineText(source) + "](" + path + ") has not reported it yet.\n\n")
		w.Write(f.citations())
		return
	}
	w.Write("Now " + bold(f.value()) + ", last reported at block " + num(f.height) + ".\n\n")
	w.Write("Reported by [" + sanitize.InlineText(source) + "](" + path + "). Kini proves which realm said this, not that it is right: [read its code](" + path + "$source).\n\n")

	w.Write("## Changes\n\n```mermaid\ntimeline\n")
	history := f.history()
	for i, c := range history {
		if i < len(history)-10 {
			continue // more would not fit
		}
		w.Write("block " + num(c.height) + " : " + label(c.value) + "\n")
	}
	w.Write("```\n\n")
	for i := len(history) - 1; i >= 0; i-- {
		if c := history[i]; c.note != "" {
			w.Write("- Block " + num(c.height) + ", " + bold(c.value) + reason(c.note) + "\n")
		}
	}
	w.Write("\n")

	w.Write(f.citations())
}

// citations lists every claim that depends on f and, under each, the conclusions
// that rest on it: all that can change when f does.
func (f *fact) citations() string {
	if len(f.citedBy) == 0 {
		return ""
	}
	// ponytail: the first maxImpact only; page this if a fact ever gets more.
	room := maxImpact
	return "## What depends on it\n\n" + impact(newMemo(), f.citedBy, "", &room)
}

func impact(m *memo, refs []premise, indent string, room *int) string {
	out := ""
	for _, p := range refs {
		if *room == 0 {
			return out + indent + "- and more\n"
		}
		*room--
		s := p.find()
		out += indent + "- " + m.verdict(p, 0).String() + ": " + sanitize.InlineText(s.text) + ", in " + getArticle(p.article).link() + "\n"
		out += impact(m, s.above, indent+"  ", room)
	}
	return out
}

func reason(note string) string {
	if note == "" {
		return ""
	}
	return ": " + sanitize.InlineText(note)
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
| UNSUPPORTED | A conclusion, and something it rests on no longer holds |

A claim can also compare two facts, such as reserves and supply: use the key of the second fact as the expected value. A deadline holds until a date.

To keep a number in the text itself up to date, write its key between double braces: {{gno.land/r/name/realm:fact-name}}.

A conclusion rests on other claims instead of a fact. When one of them breaks, every conclusion above it is marked too, in any article by any author. A conclusion is never called false, so "this conclusion does not hold" is never proven either.

To tie a paragraph to a claim, write [claim 2] in it. The paragraph is struck out while claim 2 is not TRUE.

The author of an article can let others change it with SetEditor.

## Report a fact from your realm

Add one line where your value changes. The claims follow in the same transaction.

` + "```go\n" + `import "gno.land/r/nym-kiniapp001/kini/v5"

func SetPrice(cur realm, price int) {
	// ... your own checks and state ...
	kini.Record(cross(cur), "coffee-price", strconv.Itoa(price))
}
` + "```\n" + `
Use RecordWithNote to add a short reason, such as "beans got dearer". The fact is stored under your realm path. No wallet and no other realm can write it. Record never panics: it returns false and changes nothing if it refuses.

## Use a claim in your realm

` + "```go\n" + `kini.Require(1, 2) // stops here unless claim 1.2 is TRUE
` + "```\n" + `
Status(1, 2) returns the status as text, if you would rather decide yourself.

## Read it from a program

StatusAt(article, claim, block) tells how a claim stood at an earlier block. Add ?at=block to an article to see it.

Render the paths ` + "`json`" + ` (20 articles a page, then ` + "`json?page=2`" + `), ` + "`json/1`" + `, ` + "`json/1?at=block`" + `, ` + "`json/f`" + ` and ` + "`json/f?of=gno.land/r/name/realm`" + ` with vm/qrender.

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
func (a *article) summary(m *memo, at int64) string {
	if len(a.claims) == 0 {
		return "no claims yet"
	}
	count := map[claim.Status]int{}
	for _, s := range a.claims {
		count[m.verdict(premise{article: a.id, n: s.n}, at)]++
	}
	var parts []string
	for _, st := range []claim.Status{claim.False, claim.Unsupported, claim.Stale, claim.NoData, claim.True} {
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

func (f *fact) previous() string {
	history := f.history()
	if len(history) < 2 {
		return "nothing"
	}
	return history[len(history)-2].value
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

func renderIndexJSON(w *mux.ResponseWriter, req *mux.Request) {
	m, page := newMemo(), pageOf(req)
	w.Write(`{"height":` + num(runtime.ChainHeight()) + `,"articles":[`)
	first := true
	articles.ReverseIterateByOffset((page-1)*jsonSize, jsonSize, func(_ string, v any) bool {
		if !first {
			w.Write(",")
		}
		first = false
		w.Write(v.(*article).json(m, false, 0))
		return false
	})
	w.Write(`],"more":` + strconv.FormatBool(page*jsonSize < articles.Size()) + `,"picks":[`)
	for i, id := range picks {
		if i > 0 {
			w.Write(",")
		}
		w.Write(itoa(id))
	}
	w.Write(`],"recent":[`)
	for i, id := range recent {
		if i > 0 {
			w.Write(",")
		}
		f := factsByID.Get(idKey(id)).(*fact)
		w.Write(`{"fact":` + quote(f.key) + `,"factID":` + itoa(id) + `,"from":` + quote(f.previous()) + `,"to":` + quote(f.value()) +
			`,"note":` + quote(f.last().note) + `,"height":` + num(f.last().height) + "}")
	}
	w.Write("]}")
}

func renderArticleJSON(w *mux.ResponseWriter, req *mux.Request) {
	a := getArticle(atoi(req.GetVar("id")))
	if a == nil {
		w.Write("null")
		return
	}
	w.Write(a.json(newMemo(), true, int64(atoi(req.Query.Get("at")))))
}

// json describes an article at a block or, for 0, now. full adds the text, what
// it shows and the story of every claim.
func (a *article) json(m *memo, full bool, at int64) string {
	out := `{"id":` + itoa(a.id) + `,"title":` + quote(a.title) + `,"author":` + quote(a.author.String()) +
		`,"revision":` + itoa(a.revision) + `,"height":` + num(a.height)
	if full {
		out += `,"body":` + quote(a.body) + `,"live":` + a.liveJSON(m, at)
		if len(a.editors) > 0 {
			out += `,"editors":[`
			for i, e := range a.editors {
				if i > 0 {
					out += ","
				}
				out += quote(e.String())
			}
			out += "]"
		}
		if at > 0 {
			out += `,"at":` + num(at)
		}
	}
	out += `,"claims":[`
	for i, s := range a.claims {
		if i > 0 {
			out += ","
		}
		self := premise{article: a.id, n: s.n}
		out += `{"n":` + itoa(s.n) + `,"text":` + quote(s.text) + `,"status":` + quote(m.verdict(self, at).String())
		switch {
		case s.until != 0:
			out += `,"until":` + quote(s.deadline())
		case s.fact == nil:
			out += `,"restsOn":` + premisesJSON(m, s.restsOn, at)
		default:
			out += s.factJSON(m, at)
		}
		if full {
			out += `,"added":` + num(s.added)
			if at == 0 && s.until == 0 {
				out += `,"since":` + num(m.since(self, s)) + `,"flips":` + m.flips(self, s)
			}
		}
		out += "}"
	}
	return out + "]}"
}

// factJSON is the part of a claim that is about its fact.
func (s *statement) factJSON(m *memo, at int64) string {
	out := `,"fact":` + quote(s.fact.key) + `,"op":` + quote(s.op)
	want := s.want
	if s.other != nil {
		other, _ := m.changeAt(s.other, at)
		want = other.value
		out += `,"wantFact":` + quote(s.other.key)
	}
	out += `,"want":` + quote(want) + `,"maxAge":` + num(s.maxAge)
	if at == 0 {
		out += `,"left":` + num(s.left())
	}
	c, ok := m.changeAt(s.fact, at)
	if !ok {
		return out
	}
	out += `,"now":` + quote(c.value)
	if c.note != "" {
		out += `,"note":` + quote(c.note)
	}
	if at == 0 {
		c.height = s.fact.height // the last report, even if nothing changed
	}
	return out + `,"reported":` + num(c.height) + `,"factID":` + itoa(s.fact.id)
}

func (f *fact) json() string {
	value := ""
	if f.reported() {
		value = f.value()
	}
	return `"id":` + itoa(f.id) + `,"key":` + quote(f.key) + `,"value":` + quote(value) + `,"height":` + num(f.height)
}

// renderFactsJSON lists the newest 100 facts or, with ?of=<realm path>, the first
// 100 of one realm. Readers that count on certain realms should ask for those,
// because anybody can fill the list of the newest.
func renderFactsJSON(w *mux.ResponseWriter, req *mux.Request) {
	out, n := "", 0
	add := func(_ string, v any) bool {
		if out != "" {
			out += ","
		}
		out += "{" + v.(*fact).json() + "}"
		n++
		return n == 100
	}
	if of := req.Query.Get("of"); of != "" {
		facts.Iterate(of+":", of+";", add) // ";" comes right after ":"
	} else {
		factsByID.ReverseIterate("", "", add)
	}
	w.Write("[" + out + "]")
}

func renderFactJSON(w *mux.ResponseWriter, req *mux.Request) {
	f, ok := factsByID.Get(idKey(atoi(req.GetVar("id")))).(*fact)
	if !ok {
		w.Write("null")
		return
	}
	out := ""
	for _, c := range f.history() {
		if out != "" {
			out += ","
		}
		out += `{"value":` + quote(c.value) + `,"note":` + quote(c.note) + `,"height":` + num(c.height) + "}"
	}
	w.Write("{" + f.json() + `,"history":[` + out + "]}")
}

func premisesJSON(m *memo, premises []premise, at int64) string {
	out := "["
	for i, p := range premises {
		if i > 0 {
			out += ","
		}
		text, status := "", ""
		if base := p.find(); base != nil { // a removed claim has no text and no status
			text, status = base.text, m.verdict(p, at).String()
		}
		out += `{"article":` + itoa(p.article) + `,"n":` + itoa(p.n) + `,"text":` + quote(text) + `,"status":` + quote(status)
		if p.not {
			out += `,"not":true`
		}
		out += "}"
	}
	return out + "]"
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
