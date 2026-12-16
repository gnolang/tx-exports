// Package lorekeeper is a community wiki that lives in a realm.
//
// gnoweb renders it straight from Render(), so reading and editing need no
// separate frontend. Every edit is a transaction that appends a revision, so
// each page carries its full on-chain history, line diffs between any two
// revisions, and one-call reverts. Pages link to each other with [[slug]]
// and list their backlinks; anyone can fork a page to a new slug and compare
// it with the original. Other realms can embed any page with Page(slug) or
// Section(slug, heading).
package lorekeeper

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
	EventPageUnlisted = "PageUnlisted"
	EventAdminOffered = "AdminOffered"
	EventAdminChanged = "AdminChanged"
	EventWikiRetired  = "WikiRetired"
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
	// Trusted records that the author was the admin or the page's maintainer
	// when the revision was written. It is fixed then: handing the admin
	// role to another address does not change which revisions are stable.
	Trusted bool
	// Reviews are the readers' checks and flags of this revision.
	Reviews []*Review
}

// PageData is the stored state of a page.
type PageData struct {
	Slug    string
	Creator address
	Locked  bool
	Revs    []*Revision
	// Hidden is set when the admin unlists the page: it stays readable at
	// its address but leaves the home page lists and the _llms index.
	Hidden bool
	// ForkOf and ForkRev name the page and revision this page was forked
	// from, if any.
	ForkOf  string
	ForkRev int
	// AdminUnlocked is set when the admin unlocks the page. The creator can
	// no longer lock it after that, so locking cannot be used to squat a
	// page the admin has reopened.
	AdminUnlocked bool
	// Maintainer is the namespace owner who claimed a package docs page.
	Maintainer address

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

var (
	pages    = avl.NewTree() // slug -> *PageData
	forks    = avl.NewTree() // "source/fork" -> true
	recent   []recentEdit    // oldest first, capped at recentSize
	admin    address
	totalEds int

	// offeredAdmin is the address SetAdmin offered the role to, until it
	// accepts.
	offeredAdmin address
	// retired is the realm that replaced this wiki, once Retire was called.
	retired string
)

// reserved are the pages the wiki's own views point at. Only the admin can
// create them, so nobody can take "created by" on the page the home page
// sends every AI assistant to in the minutes between deploy and seeding.
// Once they exist, anyone can edit them like any other page.
var reserved = []string{aiStart, errorsPage, fieldReport, "welcome"}

// The admin is the account that deployed the wiki. OriginCaller is safe here
// and nowhere else: init runs once, in the deploy itself (or, under the inert
// policy, when the package is enabled, where the chain sets OriginCaller to
// the creator of the package, not the approver), so no realm can call it.
// Every check after init uses cur.Previous().
func init() {
	admin = unsafe.OriginCaller()
}

// ---------------------------------------------------------------------------
// Transactions

// Edit creates the page slug or appends a new revision to it, and returns
// the new revision number (1-based).
func Edit(cur realm, slug, body, summary string) int {
	assertLive()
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
		assertCanCreate(slug, caller)
		p = &PageData{Slug: slug, Creator: caller}
		pages.Set(slug, p)
	} else {
		assertCanEdit(p, caller)
		if p.Current().Body == body {
			panic("no changes")
		}
	}

	rev := appendRev(p, caller, body, summary, 0)
	chain.Emit(EventPageEdited, "slug", slug, "rev", strconv.Itoa(rev), "author", caller.String())
	return rev
}

// Revert appends a new revision whose body equals revision rev, and returns
// the new revision number. History is never deleted.
func Revert(cur realm, slug string, rev int) int {
	assertLive()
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

	n := appendRev(p, caller, target.Body, "Revert to r"+strconv.Itoa(rev), rev)
	chain.Emit(EventPageReverted, "slug", slug, "rev", strconv.Itoa(n), "to", strconv.Itoa(rev), "author", caller.String())
	return n
}

// Fork copies the current revision of slug into a new page newSlug that the
// caller creates and owns. The fork remembers where it came from, so its
// page links back to the original and can be compared with it. Locked pages
// can be forked: that is how to propose changes to them.
func Fork(cur realm, slug, newSlug string) int {
	assertLive()
	caller := cur.Previous().Address()

	src := mustPage(slug)
	newSlug = strings.TrimSpace(newSlug)
	assertSlug(newSlug)
	if getPage(newSlug) != nil {
		panic("page " + strconv.Quote(newSlug) + " already exists")
	}
	assertCanCreate(newSlug, caller)

	srcRev := len(src.Revs)
	p := &PageData{Slug: newSlug, Creator: caller, ForkOf: slug, ForkRev: srcRev}
	pages.Set(newSlug, p)
	forks.Set(slug+"/"+newSlug, true)
	rev := appendRev(p, caller, src.Current().Body, "Fork of "+slug+" r"+strconv.Itoa(srcRev), 0)
	chain.Emit(EventPageForked, "slug", newSlug, "from", slug, "fromRev", strconv.Itoa(srcRev), "author", caller.String())
	return rev
}

// Lock locks or unlocks a page. Only the page's owner (see canManage) or the
// admin may do it. A locked page can be edited only by them. Once the admin
// unlocks a page, only the admin can lock it again.
func Lock(cur realm, slug string, locked bool) {
	caller := cur.Previous().Address()
	p := mustPage(slug)
	if !canManage(p, caller) {
		if isPkgSlug(slug) {
			panic("only the maintainer or the admin can lock a package docs page; the namespace owner can Claim it first")
		}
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

// Unlist takes a page off the home page lists and the _llms index, or puts
// it back. The page keeps its address, text and history. Admin only: lists
// are sorted by name, so this is the answer to spam named to sort first.
func Unlist(cur realm, slug string, hidden bool) {
	assertAdmin(cur.Previous().Address())
	p := mustPage(slug)
	if p.Hidden == hidden {
		panic("page " + strconv.Quote(slug) + " is already " + listWord(hidden))
	}
	p.Hidden = hidden
	if hidden {
		unindexPage(slug)
	} else {
		indexPage(slug)
	}
	chain.Emit(EventPageUnlisted, "slug", slug, "unlisted", strconv.FormatBool(hidden))
}

// SetAdmin offers the admin role to another address. Nothing changes until
// that address calls AcceptAdmin, so a mistyped address cannot lose the
// role. Offer it to the current admin to withdraw an offer.
func SetAdmin(cur realm, newAdmin address) {
	assertAdmin(cur.Previous().Address())
	if !newAdmin.IsValid() {
		panic("invalid address")
	}
	offeredAdmin = newAdmin
	if newAdmin == admin {
		offeredAdmin = ""
	}
	chain.Emit(EventAdminOffered, "to", newAdmin.String(), "by", admin.String())
}

// AcceptAdmin makes the caller the admin, if SetAdmin offered it the role.
// Revisions the previous admin wrote or checked stay stable.
func AcceptAdmin(cur realm) {
	caller := cur.Previous().Address()
	if offeredAdmin == "" || caller != offeredAdmin {
		panic("the admin role was not offered to you")
	}
	chain.Emit(EventAdminChanged, "from", admin.String(), "to", caller.String())
	admin = caller
	offeredAdmin = ""
}

// Retire marks the wiki as replaced by the realm successor, for example
// "gno.land/r/alice/lorekeeper2": every page shows where it moved, and
// edits, reverts, forks, claims and reviews are refused from then on.
// Reading keeps working, so the new realm, or anyone, can copy every page
// and its history with Slugs, RevisionCount, SourceAt and RevisionInfo.
// Deployed code cannot be changed; this is how a fixed version takes over.
// Retire("") reopens the wiki. Admin only.
func Retire(cur realm, successor string) {
	assertAdmin(cur.Previous().Address())
	successor = strings.TrimSpace(successor)
	if successor != "" && (!strings.HasPrefix(successor, "gno.land/r/") || PkgSlug(successor) == "") {
		panic("successor must be a realm path like gno.land/r/<namespace>/<name>")
	}
	if successor == pkgPath {
		panic("successor is this realm")
	}
	retired = successor
	chain.Emit(EventWikiRetired, "successor", successor)
}

// ---------------------------------------------------------------------------
// Read API (no crossing needed; other realms can import and call these)

// Page returns the current Markdown body of slug, or "" if it does not exist.
//
// The text is ready to return from your own Render. Anyone can write page
// text, so it is passed through the chain's sanitizer for user Markdown
// (p/nt/markdown/sanitize, BlockRich): forms, buttons and gno-* containers
// are escaped, because a form in an embedded page would call your realm's
// functions, and an open code fence or HTML block is closed, so the page
// cannot swallow what you print after it. [[wiki links]] are turned into
// links to the wiki. Use Source for the exact text, and StablePage for the
// revision the admin or the page's maintainer vouched for.
func Page(slug string) string {
	return renderBody(Source(slug))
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
	return renderBody(p.Revs[rev-1].Body)
}

// Section returns one section of slug: the heading line that matches
// heading (case-insensitive, without the leading #) and everything up to the
// next heading of the same or a higher level. Returns "" if not found.
// The text is sanitized like Page.
func Section(slug, heading string) string {
	return renderBody(extractSection(Source(slug), heading, 0))
}

// SourceAt returns the exact body of revision rev of slug, or "". Like
// Source, it is untrusted user text.
func SourceAt(slug string, rev int) string {
	p := getPage(slug)
	if p == nil || rev < 1 || rev > len(p.Revs) {
		return ""
	}
	return p.Revs[rev-1].Body
}

// StablePage returns the stable revision of slug (see StableRev), sanitized
// like Page, or "" if the page has none. A realm that shows wiki text to its
// own users should embed this, not Page: Page is the newest revision, which
// anyone may have written a block ago.
func StablePage(slug string) string {
	return PageAt(slug, StableRev(slug))
}

// StableSection is Section for the stable revision of slug.
func StableSection(slug, heading string) string {
	return renderBody(extractSection(SourceAt(slug, StableRev(slug)), heading, 0))
}

// Slugs returns up to limit page names in sorted order, starting at offset.
// Every page is included, unlisted ones too: with RevisionCount, SourceAt
// and RevisionInfo it reads the whole wiki out of the realm.
func Slugs(offset, limit int) []string {
	if offset < 0 || limit <= 0 {
		return nil
	}
	if limit > maxSlugs {
		limit = maxSlugs
	}
	var out []string
	pages.IterateByOffset(offset, limit, func(slug string, _ any) bool {
		out = append(out, slug)
		return false
	})
	return out
}

// maxSlugs caps one Slugs call.
const maxSlugs = 500

// IsUnlisted reports whether the admin took slug off the lists.
func IsUnlisted(slug string) bool {
	p := getPage(slug)
	return p != nil && p.Hidden
}

// Successor returns the realm that replaced this wiki, or "" while it is
// live.
func Successor() string { return retired }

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

// OfferedAdmin returns the address the admin role is offered to, or "".
func OfferedAdmin() address { return offeredAdmin }

// ---------------------------------------------------------------------------
// Internals

func appendRev(p *PageData, author address, body, summary string, revertOf int) int {
	h := runtime.ChainHeight()
	prev := ""
	if len(p.Revs) > 0 {
		prev = p.Current().Body
		// Reviews belong to a revision: the new one starts unflagged.
		setFlagged(p.Slug, false)
	} else {
		indexPage(p.Slug)
	}
	// A first revision is shown as "created", so it needs no stats.
	added, removed := 0, 0
	if prev != "" {
		added, removed = changeStats(prev, body)
	}
	p.Revs = append(p.Revs, &Revision{
		Author:   author,
		Height:   h,
		Body:     body,
		Summary:  summary,
		RevertOf: revertOf,
		Added:    added,
		Removed:  removed,
		Trusted:  trustedReviewer(p, author),
	})
	n := len(p.Revs)
	totalEds++
	updateLinks(p.Slug, prev, body)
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

// changeStats returns how many lines body adds to prev and removes from it,
// or -1 and -1 when the changed region is longer than statsMaxLines.
//
// It does what linediff.ChangeStats does, and splits the changed lines with
// one range pass (see scanLines): saving a rewrite of a 14 KB page spent
// 190M gas on its line counts, and now spends 14M.
func changeStats(prev, body string) (added, removed int) {
	// The common prefix, backed off to the start of its last line.
	p := commonLen(prev, body, false)
	p = strings.LastIndexByte(prev[:p], '\n') + 1
	a, b := prev[p:], body[p:]
	// The common suffix, moved forward to the start of a line.
	n := commonLen(a, b, true)
	if n > 0 {
		if nl := strings.IndexByte(a[len(a)-n:], '\n'); nl < 0 {
			n = 0
		} else {
			n -= nl + 1
		}
	}
	ops, err := linediff.DiffLinesLimit(splitLines(a[:len(a)-n]), splitLines(b[:len(b)-n]), statsMaxLines)
	if err != nil {
		return -1, -1
	}
	return linediff.Stats(ops)
}

// commonLen returns the length of the longest common prefix of a and b, or
// of their longest common suffix. It is a binary search over whole-string
// comparisons, which the VM runs natively.
func commonLen(a, b string, suffix bool) int {
	lo, hi := 0, len(a)
	if len(b) < hi {
		hi = len(b)
	}
	for lo < hi {
		mid := (lo + hi + 1) / 2
		same := a[:mid] == b[:mid]
		if suffix {
			same = a[len(a)-mid:] == b[len(b)-mid:]
		}
		if same {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	return lo
}

// splitLines splits s into lines like linediff.Lines: no line for "", none
// after a final newline.
func splitLines(s string) []string {
	var out []string
	start := 0
	for i, c := range s {
		if c == '\n' {
			out = append(out, s[start:i])
			start = i + 1
		}
	}
	if start < len(s) {
		out = append(out, s[start:])
	}
	return out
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
	if p.Locked && !canManage(p, caller) {
		panic("page " + strconv.Quote(p.Slug) + " is locked")
	}
}

// canManage reports whether caller may lock p and edit it while locked: the
// admin, and the page's owner. A package docs page is owned by its
// maintainer, never by whoever happened to create it, so the docs of a realm
// cannot be squatted by locking them first.
func canManage(p *PageData, caller address) bool {
	if caller == admin {
		return true
	}
	if isPkgSlug(p.Slug) {
		return p.Maintainer != "" && caller == p.Maintainer
	}
	return caller == p.Creator
}

func assertAdmin(caller address) {
	if caller != admin {
		panic("only the admin can do this")
	}
}

// assertLive refuses writes once the wiki is retired.
func assertLive() {
	if retired != "" {
		panic("this wiki is retired: it moved to " + retired)
	}
}

// assertCanCreate keeps the reserved page names for the admin to create.
func assertCanCreate(slug string, caller address) {
	if caller == admin {
		return
	}
	for _, r := range reserved {
		if slug == r {
			panic("page " + strconv.Quote(slug) + " is created by the admin when the wiki is seeded; anyone can edit it after that")
		}
	}
}

// assertSlug allows lowercase letters, digits and single dashes, starting
// with a letter or digit, or a package docs name like "r.alice.app".
// Routes that start with "_" are therefore never page slugs.
func assertSlug(slug string) {
	if !IsValidSlug(slug) {
		panic("invalid slug " + strconv.Quote(slug) + ": use 1-64 chars of a-z, 0-9 and -, starting with a letter or digit, or r.<namespace>.<name> for a realm's docs")
	}
}

// IsValidSlug reports whether slug can name a page: an ordinary page name,
// or the docs page of a package (see PkgSlug).
func IsValidSlug(slug string) bool {
	return isPlainSlug(slug) || isPkgSlug(slug)
}

func isPlainSlug(slug string) bool {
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

func listWord(hidden bool) string {
	if hidden {
		return "unlisted"
	}
	return "listed"
}

func lockWord(locked bool) string {
	if locked {
		return "locked"
	}
	return "unlocked"
}

func normalizeBody(body string) string {
	// Browsers submit textareas with \r\n. Look for a \r first, the cheap
	// way (see scanLines): most bodies have none.
	if hasRune(body, '\r') {
		body = strings.ReplaceAll(body, "\r\n", "\n")
	}
	return strings.TrimRight(body, " \t\n")
}

func hasRune(s string, r rune) bool {
	for _, c := range s {
		if c == r {
			return true
		}
	}
	return false
}
