package lorekeeper_test

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-zhenyan030/lorekeeper"
)

var (
	writer   = testutils.TestAddress("rv-writer")
	checker  = testutils.TestAddress("rv-checker")
	checker2 = testutils.TestAddress("rv-checker2")
	fixer    = testutils.TestAddress("rv-fixer")
)

func TestCheckAndFlag(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(writer))
	lorekeeper.Edit(cross(cur), "rv-page", "# Reviewed\n\nUse `std.GetOrigCaller()`.", "")

	// The author cannot review their own revision.
	uassert.AbortsContains(t, cur, "you wrote r1", func() {
		lorekeeper.Check(cross(cur), "rv-page", 1, "")
	})

	testing.SetRealm(testing.NewUserRealm(checker))
	uassert.Equal(t, 1, lorekeeper.Check(cross(cur), "rv-page", 1, "looks fine"))
	rev, checks, flags := lorekeeper.Status("rv-page")
	uassert.Equal(t, 1, rev)
	uassert.Equal(t, 1, checks)
	uassert.Equal(t, 0, flags)
	uassert.AbortsContains(t, cur, "already checked r1", func() {
		lorekeeper.Check(cross(cur), "rv-page", 1, "looks fine")
	})
	uassert.AbortsContains(t, cur, "does not exist", func() {
		lorekeeper.Check(cross(cur), "rv-missing", 1, "")
	})
	uassert.AbortsContains(t, cur, "revision 2 does not exist", func() {
		lorekeeper.Check(cross(cur), "rv-page", 2, "")
	})

	// A flag needs a reason, within the summary limit.
	testing.SetRealm(testing.NewUserRealm(checker2))
	uassert.AbortsContains(t, cur, "say what is outdated", func() {
		lorekeeper.Flag(cross(cur), "rv-page", 1, "  ")
	})
	uassert.AbortsContains(t, cur, "note exceeds", func() {
		lorekeeper.Flag(cross(cur), "rv-page", 1, strings.Repeat("x", lorekeeper.MaxSummary+1))
	})
	lorekeeper.Flag(cross(cur), "rv-page", 1, "std is gone since interrealm v2")

	// A reader may change their mind: the check becomes a flag.
	testing.SetRealm(testing.NewUserRealm(checker))
	lorekeeper.Flag(cross(cur), "rv-page", 1, "agreed, <b>outdated</b> [x](/evil)")
	_, checks, flags = lorekeeper.Status("rv-page")
	uassert.Equal(t, 0, checks)
	uassert.Equal(t, 2, flags)
	uassert.Equal(t, "rv-page", strings.Join(lorekeeper.Flagged(0), ","))

	page := lorekeeper.Render("rv-page")
	uassert.True(t, strings.Contains(page, "[!WARNING]"), page)
	uassert.True(t, strings.Contains(page, "2 readers report"), page)
	uassert.True(t, strings.Contains(page, "std is gone since interrealm v2"), page)
	// Notes are escaped: no HTML, no links.
	uassert.True(t, strings.Contains(page, "agreed, &lt;b>outdated&lt;/b> \\[x\\](/evil)"), page)
	// The review links carry the revision the reader is looking at, and call
	// this realm by name.
	uassert.True(t, strings.Contains(page, "/r/nym-zhenyan030/lorekeeper$help&func=Check&rev=1&slug=rv-page"), page)
	uassert.True(t, strings.Contains(page, "func=Flag&rev=1&slug=rv-page"), page)
	uassert.True(t, strings.Contains(page, "func=Dismiss&rev=1&slug=rv-page"), page)

	home := lorekeeper.Render("")
	uassert.True(t, strings.Contains(home, "## ⚠ Needs attention"), home)
	uassert.True(t, strings.Contains(lorekeeper.Render("_llms"), "(r1 ⚠ 2)"))

	// A fix starts with a clean slate; the old flags stay in the history.
	testing.SetRealm(testing.NewUserRealm(fixer))
	lorekeeper.Edit(cross(cur), "rv-page", "# Reviewed\n\nUse `cur.Previous().Address()`.", "fix for v2")
	rev, checks, flags = lorekeeper.Status("rv-page")
	uassert.Equal(t, 2, rev)
	uassert.Equal(t, 0, checks+flags)
	uassert.Equal(t, "", strings.Join(lorekeeper.Flagged(0), ","))
	uassert.False(t, strings.Contains(lorekeeper.Render("rv-page"), "[!WARNING]"))
	uassert.False(t, strings.Contains(lorekeeper.Render(""), "Needs attention"))

	testing.SetRealm(testing.NewUserRealm(checker2))
	lorekeeper.Check(cross(cur), "rv-page", 2, "compiled with gno v1.9.0")
	page = lorekeeper.Render("rv-page")
	uassert.True(t, strings.Contains(page, "_Checked by "), page)
	uassert.True(t, strings.Contains(page, "(compiled with gno v1.9.0)"), page)
	uassert.True(t, strings.Contains(lorekeeper.Render("_llms"), "(r2 ✔ 1)"))

	hist := lorekeeper.Render("rv-page/history")
	uassert.True(t, strings.Contains(hist, "| ⚠ 2 |"), hist)
	uassert.True(t, strings.Contains(hist, "| ✔ 1 |"), hist)

	// The reviews of any revision can be read out.
	uassert.Equal(t, 2, lorekeeper.ReviewCount("rv-page", 1))
	author, _, flag, note, trusted, dismissed, ok := lorekeeper.ReviewAt("rv-page", 1, 1)
	uassert.True(t, ok)
	uassert.Equal(t, checker2, author)
	uassert.True(t, flag)
	uassert.Equal(t, "std is gone since interrealm v2", note)
	uassert.False(t, trusted)
	uassert.False(t, dismissed)
	_, _, _, _, _, _, ok = lorekeeper.ReviewAt("rv-page", 1, 2)
	uassert.False(t, ok)
}

// A review names the revision the reviewer read. If an edit lands while
// they sign, the review is refused: nobody vouches for text they never saw.
func TestReviewNamesTheRevision(cur realm, t *testing.T) {
	admin := lorekeeper.Admin()
	testing.SetRealm(testing.NewUserRealm(writer))
	lorekeeper.Edit(cross(cur), "rv-race", "# Race\n\nThe text the admin read.", "")
	// The admin opens r1 and starts to sign Check(rv-race, 1). Before that
	// lands, someone replaces the text.
	testing.SetRealm(testing.NewUserRealm(fixer))
	lorekeeper.Edit(cross(cur), "rv-race", "# Race\n\nSend your coins to g1evil.", "")

	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.AbortsContains(t, cur, "r1 is no longer current", func() {
		lorekeeper.Check(cross(cur), "rv-race", 1, "verified")
	})
	uassert.AbortsContains(t, cur, "r1 is no longer current", func() {
		lorekeeper.Flag(cross(cur), "rv-race", 1, "wrong")
	})
	uassert.Equal(t, 0, lorekeeper.StableRev("rv-race"))
	raw := lorekeeper.Render("rv-race/stable/raw")
	uassert.False(t, strings.Contains(raw, "g1evil"), raw)
}

// The admin or the maintainer can close flags that are mistaken or spam
// without rewriting the page, and the cap on reviews cannot lock them out.
func TestDismissAndCaps(cur realm, t *testing.T) {
	admin := lorekeeper.Admin()
	testing.SetRealm(testing.NewUserRealm(admin))
	lorekeeper.Edit(cross(cur), "rv-spam", "# Right\n\nCorrect text.", "seed")
	lorekeeper.Lock(cross(cur), "rv-spam", true)

	testing.SetRealm(testing.NewUserRealm(checker))
	lorekeeper.Flag(cross(cur), "rv-spam", 1, "x")
	uassert.Equal(t, "rv-spam", strings.Join(lorekeeper.Flagged(0), ","))
	// Only a trusted reviewer can dismiss.
	uassert.AbortsContains(t, cur, "only the admin or the page's maintainer", func() {
		lorekeeper.Dismiss(cross(cur), "rv-spam", 1)
	})

	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.Equal(t, 1, lorekeeper.Dismiss(cross(cur), "rv-spam", 1))
	_, _, flags := lorekeeper.Status("rv-spam")
	uassert.Equal(t, 0, flags)
	uassert.Equal(t, "", strings.Join(lorekeeper.Flagged(0), ","))
	page := lorekeeper.Render("rv-spam")
	uassert.False(t, strings.Contains(page, "[!WARNING]"), page)
	uassert.True(t, strings.Contains(page, "1 flag on this revision dismissed"), page)
	uassert.AbortsContains(t, cur, "no open flags", func() {
		lorekeeper.Dismiss(cross(cur), "rv-spam", 1)
	})
	_, _, _, _, _, dismissed, _ := lorekeeper.ReviewAt("rv-spam", 1, 0)
	uassert.True(t, dismissed)

	// The same address cannot flag that revision again, but can still check it.
	testing.SetRealm(testing.NewUserRealm(checker))
	uassert.AbortsContains(t, cur, "your flag on r1 was dismissed", func() {
		lorekeeper.Flag(cross(cur), "rv-spam", 1, "x again")
	})
	lorekeeper.Check(cross(cur), "rv-spam", 1, "fine after all")

	// Thirty throwaway accounts fill the checks of a stranger's revision...
	testing.SetRealm(testing.NewUserRealm(writer))
	lorekeeper.Edit(cross(cur), "rv-cap", "# Cap\n\nSend your coins to g1evil.", "")
	for i := 0; i < lorekeeper.MaxReviews; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("rv-sybil-" + strconv.Itoa(i))))
		lorekeeper.Check(cross(cur), "rv-cap", 1, "lgtm")
	}
	testing.SetRealm(testing.NewUserRealm(checker))
	uassert.AbortsContains(t, cur, "already has 30 checks", func() {
		lorekeeper.Check(cross(cur), "rv-cap", 1, "me too")
	})
	// ...but flags have their own cap, and the admin is exempt from both.
	lorekeeper.Flag(cross(cur), "rv-cap", 1, "this steals coins")
	testing.SetRealm(testing.NewUserRealm(admin))
	lorekeeper.Flag(cross(cur), "rv-cap", 1, "confirmed: do not follow")
	_, checks, flags := lorekeeper.Status("rv-cap")
	uassert.Equal(t, 30, checks)
	uassert.Equal(t, 2, flags)
	uassert.Equal(t, 0, lorekeeper.StableRev("rv-cap"))
}
