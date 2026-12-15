// Package kini publishes articles that know when they stop being true.
//
// A realm reports a fact with Record. An author writes a claim about that fact
// in an article. The status of the claim is worked out from the fact every time
// the article is read. It is never stored, so it cannot lag behind the data.
//
// Kini proves which realm reported a value. It does not prove that the realm is
// honest, so every fact links to the source code of the realm behind it.
package kini

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nym-kiniapp001/claim/v0"
)

const (
	maxName    = 64
	maxValue   = 128
	maxTitle   = 120
	maxBody    = 8000
	maxText    = 200
	maxKey     = 320
	maxClaims  = 20
	maxHistory = 10
	maxRecent  = 10
)

// fact is the latest value one realm reported under one name. It exists before
// the first report if a claim already refers to it.
type fact struct {
	id      int
	key     string   // "<realm path>:<name>"
	height  int64    // last report, even if the value stayed the same
	history []change // oldest first; the last one is the current value
	citedBy []int    // article id, once per claim
}

type change struct {
	value  string
	height int64
}

type statement struct {
	n      int // stable number within the article
	text   string
	fact   *fact
	op     string
	want   string
	maxAge int64
}

type article struct {
	id       int
	title    string
	body     string
	author   address
	revision int
	height   int64
	lastN    int
	claims   []statement
}

var (
	facts     avl.Tree // key -> *fact
	factsByID avl.Tree // id -> *fact
	articles  avl.Tree // id -> *article
	recent    []int    // cited facts whose value changed, newest first
)

// Record reports the current value of a fact owned by the calling realm:
//
//	kini.Record(cross(cur), "coffee-price", "25000")
//
// Only a realm can record, and only under its own path. Record never panics and
// changes nothing when it refuses, so it is safe to call from a function that
// must not fail. It returns false if the caller is not a realm, or if the name
// or the value is not acceptable.
func Record(cur realm, name, value string) bool {
	source, _, _ := chain.SplitPkgSubPath(cur.Previous().PkgPath())
	if !isRealmPath(source) || !validName(name) || !validLine(value, maxValue) {
		return false
	}
	f := factFor(source + ":" + name)
	f.height = runtime.ChainHeight()
	known := f.reported()
	if known && f.value() == value {
		return true
	}
	f.history = append(f.history, change{value, f.height})
	if len(f.history) > maxHistory {
		f.history = append([]change{}, f.history[len(f.history)-maxHistory:]...)
	}
	if known && len(f.citedBy) > 0 {
		remember(f.id)
	}
	chain.Emit("FactChanged", "fact", f.key, "value", value)
	return true
}

// Publish stores a new article and returns its number.
func Publish(cur realm, title, body string) int {
	checkText(title, body)
	a := &article{
		id:       articles.Size() + 1,
		title:    title,
		body:     body,
		author:   cur.Previous().Address(),
		revision: 1,
		height:   runtime.ChainHeight(),
	}
	articles.Set(idKey(a.id), a)
	chain.Emit("ArticlePublished", "article", itoa(a.id))
	return a.id
}

// Edit replaces the title and body of an article. Claims are kept.
func Edit(cur realm, id int, title, body string) {
	a := mustOwn(id, cur.Previous().Address())
	checkText(title, body)
	a.title, a.body = title, body
	a.touch()
}

// AddClaim attaches a checked statement to an article and returns its number.
//
// fact is "<realm path>:<name>"; it may be a fact that was not reported yet.
// op is "is", "is-not", "at-least" or "at-most". maxAge is how many blocks a
// report stays good for; 0 means it never goes stale.
func AddClaim(cur realm, id int, text, fact, op, want string, maxAge int64) int {
	a := mustOwn(id, cur.Previous().Address())
	if len(a.claims) >= maxClaims {
		panic("an article can hold at most " + itoa(maxClaims) + " claims")
	}
	if !validLine(text, maxText) {
		panic("the claim must be one line of 1 to " + itoa(maxText) + " bytes")
	}
	if !validKey(fact) {
		panic(`fact must look like "gno.land/r/name/realm:fact-name"`)
	}
	if !claim.ValidOp(op) {
		panic(`op must be "is", "is-not", "at-least" or "at-most"`)
	}
	if !validLine(want, maxValue) {
		panic("the expected value must be one line of 1 to " + itoa(maxValue) + " bytes")
	}
	if (op == claim.AtLeast || op == claim.AtMost) && !claim.IsNumber(want) {
		panic("at-least and at-most need a number")
	}
	if maxAge < 0 {
		panic("maxAge cannot be negative")
	}
	a.lastN++
	f := factFor(fact)
	f.citedBy = append(f.citedBy, a.id)
	a.claims = append(a.claims, statement{a.lastN, text, f, op, want, maxAge})
	a.touch()
	return a.lastN
}

// RemoveClaim removes one claim from an article.
func RemoveClaim(cur realm, id, number int) {
	a := mustOwn(id, cur.Previous().Address())
	for i, s := range a.claims {
		if s.n == number {
			a.claims = append(append([]statement{}, a.claims[:i]...), a.claims[i+1:]...)
			s.fact.uncite(a.id)
			a.touch()
			return
		}
	}
	panic("no such claim")
}

// Status returns "TRUE", "NO LONGER TRUE", "STALE" or "NO DATA" for a claim, so
// other realms can act on it. It returns "" if there is no such claim.
func Status(id, number int) string {
	if a := getArticle(id); a != nil {
		for _, s := range a.claims {
			if s.n == number {
				return s.status().String()
			}
		}
	}
	return ""
}

// Fact returns the latest value reported for a key and the block of that report.
func Fact(key string) (value string, height int64, ok bool) {
	f, found := facts.Get(key).(*fact)
	if !found || !f.reported() {
		return "", 0, false
	}
	return f.value(), f.height, true
}

func (s statement) status() claim.Status {
	if !s.fact.reported() {
		return claim.NoData
	}
	return claim.Evaluate(s.fact.value(), s.op, s.want, runtime.ChainHeight()-s.fact.height, s.maxAge)
}

// factFor returns the fact stored under key, creating an unreported one if needed.
func factFor(key string) *fact {
	f, ok := facts.Get(key).(*fact)
	if !ok {
		f = &fact{id: facts.Size() + 1, key: key}
		facts.Set(key, f)
		factsByID.Set(idKey(f.id), f)
	}
	return f
}

func (f *fact) reported() bool { return len(f.history) > 0 }

func (f *fact) value() string { return f.history[len(f.history)-1].value }

func (f *fact) uncite(id int) {
	for i, got := range f.citedBy {
		if got == id {
			f.citedBy = append(append([]int{}, f.citedBy[:i]...), f.citedBy[i+1:]...)
			return
		}
	}
}

func (a *article) touch() {
	a.revision++
	a.height = runtime.ChainHeight()
	chain.Emit("ArticleEdited", "article", itoa(a.id), "revision", itoa(a.revision))
}

func getArticle(id int) *article {
	a, _ := articles.Get(idKey(id)).(*article)
	return a
}

func mustOwn(id int, caller address) *article {
	a := getArticle(id)
	if a == nil {
		panic("no such article")
	}
	if a.author != caller {
		panic("only the author can change this article")
	}
	return a
}

func remember(id int) {
	next := []int{id}
	for _, old := range recent {
		if old != id && len(next) < maxRecent {
			next = append(next, old)
		}
	}
	recent = next
}

func checkText(title, body string) {
	if !validLine(title, maxTitle) {
		panic("the title must be one line of 1 to " + itoa(maxTitle) + " bytes")
	}
	if strings.TrimSpace(body) == "" || len(body) > maxBody {
		panic("the body must be 1 to " + itoa(maxBody) + " bytes")
	}
}

// validLine accepts non-blank text without control characters.
func validLine(s string, max int) bool {
	if len(s) > max || strings.TrimSpace(s) == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < ' ' || s[i] == 0x7f {
			return false
		}
	}
	return true
}

func validName(s string) bool { return s != "" && len(s) <= maxName && only(s, "-_.") }

func isRealmPath(s string) bool {
	return strings.HasPrefix(s, "gno.land/r/") && only(s, "-_./")
}

func validKey(s string) bool {
	path, name, ok := strings.Cut(s, ":")
	return ok && len(s) <= maxKey && isRealmPath(path) && validName(name)
}

// only reports whether s holds just lower-case letters, digits and extra.
func only(s, extra string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c < 'a' || c > 'z') && (c < '0' || c > '9') && strings.IndexByte(extra, c) < 0 {
			return false
		}
	}
	return true
}

func idKey(id int) string { return seqid.ID(id).String() }
