// Realm reviews holds what people think of applications: one to five stars and, if they like, a text.
//
// An account has one review per application and can change or remove it at any time. Nobody else can, not the application's
// owner and not the author of this realm: there is no administrator. The owner can give one answer to each review.
//
// Whoever controls an application cannot review it (see apps.Controller), and neither can its operator.
//
// # When an application changes hands
//
// A review belongs to the ownership it was written under: the deed's epoch is stored with it, and stars are counted per epoch, so a
// new owner neither inherits a good name silently nor has to live with a bad one. A changed review counts for the present owner.
//
// # What stars do not prove
//
// Accounts are free, so one person can write many reviews. This realm cannot tell whether a reviewer ever used the application.
// Clients can look that up in the chain's history, and should say how many reviews an average is made of. An owner can also move an
// application to another account of their own and so begin a new count: always show the stars from before beside those of now.
package reviews

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/apps"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

const (
	MaxText     = 500 // characters, also of an answer
	PageLimit   = 50
	RenderLimit = 20
)

type review struct {
	n       int64
	author  address
	stars   int
	text    string
	epoch   int64
	written int64
	changed int64 // height of the last change, or of writing
	answer  string
	replied int64 // height of the answer; 0 without one
	speaker int64 // epoch of the owner who answered
}

// board is what is counted about one application.
type board struct {
	next int64 // number of the next review
	size int
	all  stars // under all owners
}

// stars counts the reviews with 1..5 stars.
type stars [5]int64

// The trees are small ones of 8 to a leaf: whoever fills a leaf pays for the next one.
var (
	boards  = bptree.NewBPTreeN(8) // path -> *board
	list    = bptree.NewBPTreeN(8) // path and number -> *review
	numbers = bptree.NewBPTreeN(8) // path and author -> number
	tallies = bptree.NewBPTreeN(8) // path and epoch -> *stars, so that a call never reads those of all owners
	total   int64                  // reviews that exist
)

// Post writes the caller's review of the application at path, or replaces the one they wrote before. The application needs a
// deed or a page. For accounts only, not for realms.
func Post(cur realm, path string, rating int, text string) {
	if !cur.Previous().IsUserCall() {
		panic("only people write reviews: call this directly from a wallet")
	}
	who := cur.Previous().Address()
	if !deeds.Has(path) && !apps.Has(path) {
		panic("this application has no deed and no page")
	}
	if who == apps.Controller(path) || deeds.Has(path) && who == deeds.Operator(path) {
		panic("nobody can review an application that they run")
	}
	if rating < 1 || rating > 5 {
		panic("the rating must be 1..5 stars")
	}
	apps.CheckText("text", text, 0, MaxText, true)

	b := boardOf(path)
	if b == nil {
		b = &board{}
		boards.Set(path, b)
	}
	now, epoch := runtime.ChainHeight(), epochOf(path)
	r := by(path, who)
	if r == nil {
		r = &review{n: b.next, author: who, written: now}
		b.next++
		b.size++
		total++
		list.Set(key(path, pad(r.n)), r)
		numbers.Set(key(path, who.String()), r.n)
	} else {
		b.count(path, r, -1)
	}
	r.stars, r.text, r.epoch, r.changed = rating, text, epoch, now
	b.count(path, r, 1)
	chain.Emit("Reviewed", "path", path, "by", who.String(), "stars", strconv.Itoa(rating), "epoch", itoa(epoch))
}

// Remove deletes the caller's review, with the answer to it.
func Remove(cur realm, path string) {
	r := must(path, cur.Previous().Address())
	b := boardOf(path)
	b.count(path, r, -1)
	b.size--
	total--
	list.Remove(key(path, pad(r.n)))
	numbers.Remove(key(path, r.author.String()))
	chain.Emit("ReviewRemoved", "path", path, "by", r.author.String())
}

// Answer sets the owner's answer to author's review, or removes it if text is empty. For whoever controls the application now.
func Answer(cur realm, path string, author address, text string) {
	c := apps.Controller(path)
	if c == "" || cur.Previous().Address() != c {
		panic("only whoever controls the application")
	}
	r := must(path, author)
	apps.CheckText("text", text, 0, MaxText, true)
	r.answer, r.replied, r.speaker = text, runtime.ChainHeight(), epochOf(path)
	if text == "" {
		r.replied, r.speaker = 0, 0
	}
	chain.Emit("Answered", "path", path, "author", author.String())
}

// --- views ---

// Total is the number of all reviews.
func Total() int64 { return total }

// Count is the number of reviews of one application, under all its owners.
func Count(path string) int {
	b := boardOf(path)
	if b == nil {
		return 0
	}
	return b.size
}

// Stars returns how many reviews with 1..5 stars the application has under its present owner, and how many from before.
func Stars(path string) (now, before [5]int64) {
	b := boardOf(path)
	if b == nil {
		return
	}
	if t, ok := tallies.Get(key(path, pad(epochOf(path)))).(*stars); ok {
		now = *t
	}
	for i, n := range b.all {
		before[i] = n - now[i]
	}
	return
}

// Score returns the stars of an application as JSON: {"now":[n1,..,n5],"before":[..]}.
func Score(path string) string {
	now, before := Stars(path)
	return `{"now":` + join(now) + `,"before":` + join(before) + `}`
}

// Of returns the review by author as JSON, or "" if there is none.
func Of(path string, author address) string {
	r := by(path, author)
	if r == nil {
		return ""
	}
	return r.json(path)
}

// List returns at most limit reviews, up to [PageLimit], the newest first: one JSON object per line. before is the "n" of the last one that the
// caller has seen, or negative to begin.
func List(path string, before int64, limit int) string {
	if limit < 1 || limit > PageLimit {
		panic("limit must be 1.." + strconv.Itoa(PageLimit))
	}
	var out []string
	each(path, before, limit, func(r *review) { out = append(out, r.json(path)) })
	return strings.Join(out, "\n")
}

// json also says whether the author has come to run the application since.
func (r *review) json(path string) string {
	runs := r.author == apps.Controller(path) || deeds.Has(path) && r.author == deeds.Operator(path)
	return `{"n":` + itoa(r.n) + `,"author":"` + r.author.String() + `","stars":` + strconv.Itoa(r.stars) + `,"text":` + apps.JSONString(r.text) +
		`,"epoch":` + itoa(r.epoch) + `,"written":` + itoa(r.written) + `,"changed":` + itoa(r.changed) +
		`,"answer":` + apps.JSONString(r.answer) + `,"replied":` + itoa(r.replied) + `,"speaker":` + itoa(r.speaker) +
		`,"runs":` + strconv.FormatBool(runs) + `}`
}

// Render shows the reviews of the application if path is its path.
func Render(path string) string {
	if path == "" {
		return "# Reviews\n\nStars and texts about applications. Only their authors can change them.\n\nReviews: " + itoa(total) + ", of " + strconv.Itoa(boards.Size()) + " applications.\n"
	}
	b := boardOf(path)
	if b == nil || b.size == 0 {
		return "no reviews for this path\n"
	}
	now, before := Stars(path)
	out := "# Reviews of " + sanitize.InlineText(path) + "\n\n- under the present owner: " + average(now) + "\n- before: " + average(before) + "\n\n"
	each(path, -1, RenderLimit, func(r *review) {
		out += "- " + strconv.Itoa(r.stars) + "/5 by " + r.author.String() + ": " + sanitize.InlineText(r.text) + "\n"
		if r.answer != "" {
			who, note := "the owner", ""
			if r.speaker != epochOf(path) {
				who = "an earlier owner"
			}
			if r.changed > r.replied {
				note = " (the review has changed since)"
			}
			out += "  - " + who + note + ": " + sanitize.InlineText(r.answer) + "\n"
		}
	})
	return out
}

// --- internals ---

func boardOf(path string) *board {
	b, _ := boards.Get(path).(*board)
	return b
}

func by(path string, author address) *review {
	n, ok := numbers.Get(key(path, author.String())).(int64)
	if !ok {
		return nil
	}
	return list.Get(key(path, pad(n))).(*review)
}

func must(path string, author address) *review {
	r := by(path, author)
	if r == nil {
		panic("there is no such review")
	}
	return r
}

// each calls f with the reviews of one application, the newest first, at most limit of those before number before.
func each(path string, before int64, limit int, f func(*review)) {
	end := key(path, "~")
	if before >= 0 {
		end = key(path, pad(before))
	}
	list.ReverseIterate(key(path, ""), end, func(_ string, v any) bool {
		r := v.(*review)
		if before >= 0 && r.n >= before {
			return false
		}
		f(r)
		limit--
		return limit == 0
	})
}

// key puts something under a path. Paths, addresses and numbers have no space, so no key is the beginning of another one's.
func key(path, what string) string { return path + " " + what }

// count adds d reviews like r to the stars of the application and of the review's epoch.
func (b *board) count(path string, r *review, d int64) {
	k := key(path, pad(r.epoch))
	t, ok := tallies.Get(k).(*stars)
	if !ok {
		t = &stars{}
		tallies.Set(k, t)
	}
	t[r.stars-1] += d
	b.all[r.stars-1] += d
	if *t == (stars{}) {
		tallies.Remove(k)
	}
}

func epochOf(path string) int64 {
	if !deeds.Has(path) {
		return 0
	}
	return deeds.Epoch(path)
}

func join(s [5]int64) string {
	out := make([]string, 5)
	for i, n := range s {
		out[i] = itoa(n)
	}
	return "[" + strings.Join(out, ",") + "]"
}

// average says the mean with one decimal, rounded down.
func average(s [5]int64) string {
	n, sum := int64(0), int64(0)
	for i, x := range s {
		n += x
		sum += x * int64(i+1)
	}
	if n == 0 {
		return "none"
	}
	return itoa(sum/n) + "." + itoa(sum*10/n%10) + " of 5, from " + itoa(n)
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

// pad makes numbers sort in order as tree keys.
func pad(n int64) string {
	s := itoa(n)
	return strings.Repeat("0", 19-len(s)) + s
}
