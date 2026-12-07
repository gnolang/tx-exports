// Package wiki is Commonplace: a community wiki that lives in a realm.
//
// gnoweb renders it straight from Render(), so reading and editing need no
// separate frontend. Every edit is a transaction that appends a revision, so
// each page carries its full on-chain history, line diffs between any two
// revisions, and one-call reverts. Pages link to each other with [[slug]]
// and list their backlinks; anyone can fork a page to a new slug and compare
// it with the original. Other realms can embed any page with Page(slug) or
// Section(slug, heading).
package wiki

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nym-zhenyan030/linediff"
	"gno.land/p/nt/avl/v0"
)

// Limits.
const (
	MaxBody    = 16000 // bytes per revision
	MaxSummary = 140   // bytes per edit summary
	MaxSlug    = 64

	RateWindow = 100 // blocks
	RateLimit  = 20  // edits per address per window

	recentSize  = 30
	excerptSize = 160

	// statsMaxLines bounds the diff an editor pays for when saving. Larger
	// rewrites are recorded as "large change"; their diff page still works.
	statsMaxLines = 80
)

// Event names.
const (
	EventPageEdited   = "PageEdited"
	EventPageReverted = "PageReverted"
	EventPageLocked   = "PageLocked"
	EventPageForked   = "PageForked"
)

// Revision is one stored version of a page.
type Revision struct {
	Author  address
	Height  int64
	Body    string
	Summary string
	// RevertOf is the revision number this one restored, or 0.
	RevertOf int
	// Added and Removed count changed lines against the previous revision,
	// computed once at write time. Both are -1 when the change was too
	// large to diff.
	Added   int
	Removed int
}

// PageData is the stored state of a page.
type PageData struct {
	Slug    string
	Creator address
	Locked  bool
	Revs    []*Revision
	// Out lists the pages the current revision links to with [[slug]].
	Out []string
	// ForkOf and ForkRev name the page and revision this page was forked
	// from, if any.
	ForkOf  string
	ForkRev int
	// AdminUnlocked is set when the admin unlocks the page. The creator can
	// no longer lock it after that, so locking cannot be used to squat a
	// page the admin has reopened.
	AdminUnlocked bool

	// Copied from the current revision at write time, so lists of pages
	// never load page bodies.
	Title   string
	Excerpt string
	Editor  address
	Updated int64
}

// Current returns the latest revision.
func (p *PageData) Current() *Revision { return p.Revs[len(p.Revs)-1] }

// recentEdit is an entry in the site-wide recent changes list.
type recentEdit struct {
	Slug    string
	Rev     int
	Author  address
	Height  int64
	Summary string
}

type activity struct {
	windowStart int64
	count       int
}

var (
	pages    = avl.NewTree() // slug -> *PageData
	forks    = avl.NewTree() // "source/fork" -> true
	rate     = avl.NewTree() // address -> *activity
	recent   []recentEdit    // oldest first, capped at recentSize
	admin    address
	totalEds int
)

func init() {
	admin = unsafe.OriginCaller()
}

// ---------------------------------------------------------------------------
// Transactions

// Edit creates the page slug or appends a new revision to it, and returns
// the new revision number (1-based).
func Edit(cur realm, slug, body, summary string) int {
	caller := cur.Previous().Address()

	slug = strings.TrimSpace(slug)
	assertSlug(slug)
	if len(body) > 2*MaxBody {
		panic("body exceeds " + strconv.Itoa(MaxBody) + " bytes") // before paying to scan it
	}
	body = normalizeBody(body)
	if body == "" {
		panic("body is empty")
	}
	if len(body) > MaxBody {
		panic("body exceeds " + strconv.Itoa(MaxBody) + " bytes")
	}
	summary = strings.TrimSpace(summary)
	if len(summary) > MaxSummary {
		panic("summary exceeds " + strconv.Itoa(MaxSummary) + " bytes")
	}

	p := getPage(slug)
	if p == nil {
		checkRate(caller)
		p = &PageData{Slug: slug, Creator: caller}
		pages.Set(slug, p)
	} else {
		assertCanEdit(p, caller)
		if p.Current().Body == body {
			panic("no changes")
		}
		checkRate(caller)
	}

	rev := appendRev(p, caller, body, summary, 0)
	chain.Emit(EventPageEdited, "slug", slug, "rev", strconv.Itoa(rev), "author", caller.String())
	return rev
}

// Revert appends a new revision whose body equals revision rev, and returns
// the new revision number. History is never deleted.
func Revert(cur realm, slug string, rev int) int {
	caller := cur.Previous().Address()

	p := mustPage(slug)
	assertCanEdit(p, caller)
	if rev < 1 || rev > len(p.Revs) {
		panic("revision " + strconv.Itoa(rev) + " does not exist")
	}
	if rev == len(p.Revs) {
		panic("revision " + strconv.Itoa(rev) + " is already current")
	}
	target := p.Revs[rev-1]
	if target.Body == p.Current().Body {
		panic("no changes")
	}
	checkRate(caller)

	n := appendRev(p, caller, target.Body, "Revert to r"+strconv.Itoa(rev), rev)
	chain.Emit(EventPageReverted, "slug", slug, "rev", strconv.Itoa(n), "to", strconv.Itoa(rev), "author", caller.String())
	return n
}

// Fork copies the current revision of slug into a new page newSlug that the
// caller creates and owns. The fork remembers where it came from, so its
// page links back to the original and can be compared with it. Locked pages
// can be forked: that is how to propose changes to them.
func Fork(cur realm, slug, newSlug string) int {
	caller := cur.Previous().Address()

	src := mustPage(slug)
	newSlug = strings.TrimSpace(newSlug)
	assertSlug(newSlug)
	if getPage(newSlug) != nil {
		panic("page " + strconv.Quote(newSlug) + " already exists")
	}
	checkRate(caller)

	srcRev := len(src.Revs)
	p := &PageData{Slug: newSlug, Creator: caller, ForkOf: slug, ForkRev: srcRev}
	pages.Set(newSlug, p)
	forks.Set(slug+"/"+newSlug, true)
	rev := appendRev(p, caller, src.Current().Body, "Fork of "+slug+" r"+strconv.Itoa(srcRev), 0)
	chain.Emit(EventPageForked, "slug", newSlug, "from", slug, "fromRev", strconv.Itoa(srcRev), "author", caller.String())
	return rev
}

// Lock locks or unlocks a page. Only the page creator or the admin may do
// it. A locked page can be edited only by its creator and the admin. Once
// the admin unlocks a page, only the admin can lock it again.
func Lock(cur realm, slug string, locked bool) {
	caller := cur.Previous().Address()
	p := mustPage(slug)
	if caller != p.Creator && caller != admin {
		panic("only the page creator or the admin can lock this page")
	}
	if p.Locked == locked {
		panic("page " + strconv.Quote(slug) + " is already " + lockWord(locked))
	}
	if caller != admin && p.AdminUnlocked {
		panic("the admin unlocked this page; only the admin can lock it again")
	}
	if caller == admin && !locked {
		p.AdminUnlocked = true
	}
	p.Locked = locked
	chain.Emit(EventPageLocked, "slug", slug, "locked", strconv.FormatBool(locked), "by", caller.String())
}

// SetAdmin hands the admin role to another address.
func SetAdmin(cur realm, newAdmin address) {
	if cur.Previous().Address() != admin {
		panic("only the admin can do this")
	}
	if !newAdmin.IsValid() {
		panic("invalid address")
	}
	admin = newAdmin
}

// ---------------------------------------------------------------------------
// Read API (no crossing needed; other realms can import and call these)

// Page returns the current Markdown body of slug, or "" if it does not exist.
//
// The text is ready to return from your own Render: gnoweb form tags in it
// are neutralized, because anyone can write page text and a form in an
// embedded page would call your realm's functions. Use Source for the exact
// text.
func Page(slug string) string {
	return sanitize(Source(slug))
}

// Source returns the exact current body of slug, or "". Do not render it
// as Markdown without sanitizing it: it is untrusted user text.
func Source(slug string) string {
	p := getPage(slug)
	if p == nil {
		return ""
	}
	return p.Current().Body
}

// PageAt returns the body of revision rev of slug, or "", sanitized like
// Page.
func PageAt(slug string, rev int) string {
	p := getPage(slug)
	if p == nil || rev < 1 || rev > len(p.Revs) {
		return ""
	}
	return sanitize(p.Revs[rev-1].Body)
}

// Section returns one section of slug: the heading line that matches
// heading (case-insensitive, without the leading #) and everything up to the
// next heading of the same or a higher level. Returns "" if not found.
// The text is sanitized like Page.
func Section(slug, heading string) string {
	return sanitize(extractSection(Source(slug), heading))
}

// Title returns the first "# " heading of slug, or the slug itself.
func Title(slug string) string {
	p := getPage(slug)
	if p == nil {
		return slug
	}
	return p.Title
}

// RevisionCount returns the number of revisions of slug (0 if none).
func RevisionCount(slug string) int {
	p := getPage(slug)
	if p == nil {
		return 0
	}
	return len(p.Revs)
}

// RevisionInfo returns the metadata of revision rev of slug. ok is false if
// it does not exist.
func RevisionInfo(slug string, rev int) (author address, height int64, summary string, revertOf int, ok bool) {
	p := getPage(slug)
	if p == nil || rev < 1 || rev > len(p.Revs) {
		return
	}
	r := p.Revs[rev-1]
	return r.Author, r.Height, r.Summary, r.RevertOf, true
}

// Creator returns the address that created slug.
func Creator(slug string) address {
	p := getPage(slug)
	if p == nil {
		return ""
	}
	return p.Creator
}

// IsLocked reports whether slug is locked.
func IsLocked(slug string) bool {
	p := getPage(slug)
	return p != nil && p.Locked
}

// Exists reports whether slug exists.
func Exists(slug string) bool { return getPage(slug) != nil }

// PageCount returns the number of pages.
func PageCount() int { return pages.Size() }

// EditCount returns the number of revisions across all pages.
func EditCount() int { return totalEds }

// ForkOf returns the page and revision slug was forked from, or "" and 0.
func ForkOf(slug string) (string, int) {
	p := getPage(slug)
	if p == nil {
		return "", 0
	}
	return p.ForkOf, p.ForkRev
}

// Forks returns the slugs of the pages forked from slug, sorted, at most max
// of them (0 means no cap).
func Forks(slug string, max int) []string {
	var out []string
	forks.Iterate(slug+"/", slug+"0", func(k string, _ any) bool {
		out = append(out, k[len(slug)+1:])
		return max > 0 && len(out) >= max
	})
	return out
}

// Admin returns the admin address.
func Admin() address { return admin }

// ---------------------------------------------------------------------------
// Internals

func appendRev(p *PageData, author address, body, summary string, revertOf int) int {
	h := runtime.ChainHeight()
	prev := ""
	if len(p.Revs) > 0 {
		prev = p.Current().Body
	}
	// A first revision is shown as "created", so it needs no stats.
	added, removed := 0, 0
	if prev != "" {
		var err error
		added, removed, err = linediff.ChangeStats(prev, body, statsMaxLines)
		if err != nil {
			added, removed = -1, -1
		}
	}
	p.Revs = append(p.Revs, &Revision{
		Author:   author,
		Height:   h,
		Body:     body,
		Summary:  summary,
		RevertOf: revertOf,
		Added:    added,
		Removed:  removed,
	})
	n := len(p.Revs)
	totalEds++
	updateLinks(p, body)
	p.Title = titleOf(p.Slug, body)
	p.Excerpt = excerpt(body, excerptSize)
	p.Editor = author
	p.Updated = h

	recent = append(recent, recentEdit{Slug: p.Slug, Rev: n, Author: author, Height: h, Summary: summary})
	if len(recent) > recentSize {
		recent = recent[len(recent)-recentSize:]
	}
	return n
}

func getPage(slug string) *PageData {
	v := pages.Get(slug)
	if v == nil {
		return nil
	}
	return v.(*PageData)
}

func mustPage(slug string) *PageData {
	p := getPage(slug)
	if p == nil {
		panic("page " + strconv.Quote(slug) + " does not exist")
	}
	return p
}

func assertCanEdit(p *PageData, caller address) {
	if p.Locked && caller != p.Creator && caller != admin {
		panic("page " + strconv.Quote(p.Slug) + " is locked")
	}
}

func checkRate(caller address) {
	h := runtime.ChainHeight()
	key := caller.String()
	var a *activity
	if v := rate.Get(key); v != nil {
		a = v.(*activity)
	}
	if a == nil || h-a.windowStart >= RateWindow {
		rate.Set(key, &activity{windowStart: h, count: 1})
		return
	}
	if a.count >= RateLimit {
		panic("rate limit: at most " + strconv.Itoa(RateLimit) + " edits per " + strconv.Itoa(RateWindow) + " blocks")
	}
	a.count++
}

// assertSlug allows lowercase letters, digits and single dashes, starting
// with a letter or digit. Routes that start with "_" are therefore never
// page slugs.
func assertSlug(slug string) {
	if !IsValidSlug(slug) {
		panic("invalid slug " + strconv.Quote(slug) + ": use 1-64 chars of a-z, 0-9 and -, starting with a letter or digit")
	}
}

// IsValidSlug reports whether slug can name a page.
func IsValidSlug(slug string) bool {
	if len(slug) == 0 || len(slug) > MaxSlug {
		return false
	}
	for i := 0; i < len(slug); i++ {
		c := slug[i]
		switch {
		case c >= 'a' && c <= 'z', c >= '0' && c <= '9':
		case c == '-' && i > 0 && slug[i-1] != '-':
		default:
			return false
		}
	}
	return true
}

func lockWord(locked bool) string {
	if locked {
		return "locked"
	}
	return "unlocked"
}

func normalizeBody(body string) string {
	// Browsers submit textareas with \r\n. Look for a \r first: scanning is
	// paid per byte, and most bodies have none.
	if strings.IndexByte(body, '\r') >= 0 {
		body = strings.ReplaceAll(body, "\r\n", "\n")
	}
	return strings.TrimRight(body, " \t\n")
}
