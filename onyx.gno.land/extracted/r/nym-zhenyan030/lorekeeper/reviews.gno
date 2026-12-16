package lorekeeper

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Reviews: readers vouch for or flag the current revision of a page.
//
// Wiki text goes stale, and Gno changes fast. Check says "I verified this
// revision and it is still accurate"; Flag says "this revision is outdated
// or wrong", with a reason. Both belong to one revision: the next edit starts
// with a clean slate, so a fix clears the warnings it answers. The counts are
// shown on the page, on the home page and in the _llms index, so people and
// AI tools can tell a checked page from a stale one.
//
// Both name the revision they are about. A reviewer signs for the text they
// read: if an edit lands while they sign, the call is refused instead of
// vouching for text they never saw.

const (
	// MaxReviews caps the checks, and separately the flags, kept per
	// revision. The admin and the page's maintainer are exempt, so a crowd
	// of throwaway accounts cannot fill a revision to keep them out.
	MaxReviews = 30

	EventPageReviewed   = "PageReviewed"
	EventFlagsDismissed = "FlagsDismissed"
)

// Review is one reader's verdict on a revision.
type Review struct {
	Author address
	Height int64
	Flag   bool // true: outdated or wrong; false: checked
	Note   string
	// Trusted records that the author was the admin or the page's maintainer
	// at the time of the review.
	Trusted bool
	// Dismissed marks a flag the admin or the maintainer answered without a
	// new revision. It stays in the record and no longer counts.
	Dismissed bool
}

// flagged holds the pages whose current revision has an open flag. A page
// that is no longer flagged keeps its entry, set to false: removing it would
// refund its storage deposit to whoever made the edit (see updateLinks).
var flagged = avl.NewTree() // slug -> bool

func setFlagged(slug string, on bool) {
	v := flagged.Get(slug)
	if v == nil && !on {
		return
	}
	if was, _ := v.(bool); v != nil && was == on {
		return
	}
	flagged.Set(slug, on)
}

// Check records that the caller verified revision rev of slug, which must be
// the current one, and found it accurate. note is optional, for example
// "compiled with gno v1.9.0". Returns rev.
func Check(cur realm, slug string, rev int, note string) int {
	return review(cur.Previous().Address(), slug, rev, false, note)
}

// Flag reports revision rev of slug, which must be the current one, as
// outdated or wrong. reason is required: say what is wrong so the next
// editor can fix it. Returns rev.
func Flag(cur realm, slug string, rev int, reason string) int {
	return review(cur.Previous().Address(), slug, rev, true, reason)
}

// Dismiss closes the open flags on revision rev of slug without a new
// revision: for a flag that is mistaken, or spam. Only the admin or the
// page's maintainer can do it. The flags stay in the record, marked as
// dismissed, and their authors cannot flag that revision again. Returns the
// number of flags dismissed.
func Dismiss(cur realm, slug string, rev int) int {
	assertLive()
	caller := cur.Previous().Address()
	p := mustPage(slug)
	if !trustedReviewer(p, caller) {
		panic("only the admin or the page's maintainer can dismiss flags")
	}
	if rev < 1 || rev > len(p.Revs) {
		panic("revision " + strconv.Itoa(rev) + " does not exist")
	}
	n := 0
	for _, rv := range p.Revs[rev-1].Reviews {
		if rv.Flag && !rv.Dismissed {
			rv.Dismissed = true
			n++
		}
	}
	if n == 0 {
		panic("r" + strconv.Itoa(rev) + " has no open flags")
	}
	if rev == len(p.Revs) {
		setFlagged(slug, false)
	}
	chain.Emit(EventFlagsDismissed, "slug", slug, "rev", strconv.Itoa(rev), "count", strconv.Itoa(n), "by", caller.String())
	return n
}

func review(caller address, slug string, rev int, isFlag bool, note string) int {
	assertLive()
	p := mustPage(slug)
	n := len(p.Revs)
	if rev != n {
		if rev < 1 || rev > n {
			panic("revision " + strconv.Itoa(rev) + " does not exist; the current revision of " + strconv.Quote(slug) + " is r" + strconv.Itoa(n))
		}
		panic("r" + strconv.Itoa(rev) + " is no longer current: " + strconv.Quote(slug) + " is at r" + strconv.Itoa(n) + " now. Read r" + strconv.Itoa(n) + ", then review it")
	}
	r := p.Current()
	if caller == r.Author {
		panic("you wrote r" + strconv.Itoa(n) + "; ask someone else to review it")
	}
	note = strings.TrimSpace(strings.ReplaceAll(note, "\n", " "))
	if len(note) > MaxSummary {
		panic("note exceeds " + strconv.Itoa(MaxSummary) + " bytes")
	}
	if isFlag && note == "" {
		panic("say what is outdated or wrong, so the next editor can fix it")
	}

	trusted := trustedReviewer(p, caller)
	idx, same := -1, 0
	for i, rv := range r.Reviews {
		if rv.Author == caller {
			idx = i
		} else if rv.Flag == isFlag {
			same++
		}
	}
	if idx >= 0 {
		old := r.Reviews[idx]
		if old.Flag && old.Dismissed && isFlag {
			panic("your flag on r" + strconv.Itoa(n) + " was dismissed by the admin or the maintainer; fix the page with an edit, or flag its next revision")
		}
		if old.Flag == isFlag && old.Note == note {
			panic("you already " + verdictWord(isFlag) + " r" + strconv.Itoa(n))
		}
	}
	if !trusted && same >= MaxReviews {
		panic("r" + strconv.Itoa(n) + " already has " + strconv.Itoa(MaxReviews) + " " + kindWord(isFlag))
	}

	rv := &Review{Author: caller, Height: runtime.ChainHeight(), Flag: isFlag, Note: note, Trusted: trusted}
	if idx >= 0 {
		r.Reviews[idx] = rv // a reader may change their mind
	} else {
		r.Reviews = append(r.Reviews, rv)
	}
	_, flags := countReviews(r)
	setFlagged(slug, flags > 0)
	chain.Emit(EventPageReviewed, "slug", slug, "rev", strconv.Itoa(n), "verdict", verdictWord(isFlag), "author", caller.String())
	return n
}

func verdictWord(isFlag bool) string {
	if isFlag {
		return "flagged"
	}
	return "checked"
}

func kindWord(isFlag bool) string {
	if isFlag {
		return "flags"
	}
	return "checks"
}

// countReviews returns the checks and the open flags of r.
func countReviews(r *Revision) (checks, flags int) {
	for _, rv := range r.Reviews {
		switch {
		case !rv.Flag:
			checks++
		case !rv.Dismissed:
			flags++
		}
	}
	return
}

// dismissedFlags returns how many flags of r were dismissed.
func dismissedFlags(r *Revision) int {
	n := 0
	for _, rv := range r.Reviews {
		if rv.Flag && rv.Dismissed {
			n++
		}
	}
	return n
}

// Status returns the current revision of slug and how many readers checked
// it and how many flags on it are open. rev is 0 if the page does not exist.
func Status(slug string) (rev, checks, flags int) {
	p := getPage(slug)
	if p == nil {
		return 0, 0, 0
	}
	checks, flags = countReviews(p.Current())
	return len(p.Revs), checks, flags
}

// ReviewCount returns the number of reviews of revision rev of slug.
func ReviewCount(slug string, rev int) int {
	p := getPage(slug)
	if p == nil || rev < 1 || rev > len(p.Revs) {
		return 0
	}
	return len(p.Revs[rev-1].Reviews)
}

// ReviewAt returns review i (0-based) of revision rev of slug. ok is false
// if it does not exist.
func ReviewAt(slug string, rev, i int) (author address, height int64, flag bool, note string, trusted, dismissed, ok bool) {
	p := getPage(slug)
	if p == nil || rev < 1 || rev > len(p.Revs) || i < 0 || i >= len(p.Revs[rev-1].Reviews) {
		return
	}
	rv := p.Revs[rev-1].Reviews[i]
	return rv.Author, rv.Height, rv.Flag, rv.Note, rv.Trusted, rv.Dismissed, true
}

// Flagged returns the pages whose current revision has an open flag, sorted,
// at most max of them (0 means no cap). Unlisted pages are left out.
func Flagged(max int) []string {
	var out []string
	flagged.Iterate("", "", func(k string, v any) bool {
		if on, _ := v.(bool); on && !IsUnlisted(k) {
			out = append(out, k)
		}
		return max > 0 && len(out) >= max
	})
	return out
}

// stableScan bounds how many revisions StableRev looks back through, so a
// page with a long unreviewed tail cannot push a Render past its gas cap.
const stableScan = 50

// trustedReviewer reports whether addr can vouch for a revision of p: the
// admin, or the namespace owner who claimed a package docs page.
func trustedReviewer(p *PageData, addr address) bool {
	return addr == admin || (p.Maintainer != "" && addr == p.Maintainer)
}

// vouched reports whether a trusted reviewer stands behind r: one wrote it
// or checked it, and none has an open flag on it. Trust is the one recorded
// when the revision was written or reviewed.
//
// A reader's flag does not take the vouch away. It warns, on the page, in
// the lists and on the stable view itself, and a trusted reviewer answers it
// with a fix, a flag of their own, or Dismiss. If any flag ended a vouch,
// anyone could switch off the address agents are told to read, for the price
// of one transaction.
func vouched(r *Revision) bool {
	ok := r.Trusted
	for _, rv := range r.Reviews {
		if !rv.Trusted {
			continue
		}
		if !rv.Flag {
			ok = true
		} else if !rv.Dismissed {
			return false
		}
	}
	return ok
}

// StableRev returns the latest revision of slug that the admin or the page's
// maintainer wrote or checked and has not flagged, or 0 if there is none
// among the last 50 revisions.
//
// Anyone can edit a page, so its current revision may be an edit no trusted
// reader has seen yet. An agent that acts on a page, for example by running
// its code, should read <slug>/stable/raw: that is this revision.
func StableRev(slug string) int {
	p := getPage(slug)
	if p == nil {
		return 0
	}
	for n := len(p.Revs); n >= 1 && n > len(p.Revs)-stableScan; n-- {
		if vouched(p.Revs[n-1]) {
			return n
		}
	}
	return 0
}
