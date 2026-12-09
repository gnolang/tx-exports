package plumbline

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	pl "gno.land/p/g1c0p4dvudxzymk6txumejg5g06zzyj3wu29nky2/plumbline/v1"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

func reset() {
	entries = avl_new()
	ruleHits = avl_new()
	nextID = 1
	total = 0
}

func TestEveryPageIsCleanOrIntended(t *testing.T) {
	reset()
	pl.AssertClean(t, Render(""))
	pl.AssertClean(t, Render("rules"))
	pl.AssertClean(t, Render("demo"))
	pl.AssertClean(t, Render("selfcheck"))
	pl.AssertClean(t, Render("nothing-here"))
	pl.AssertClean(t, Render("entry/abc"))
	pl.AssertClean(t, Render("entry/7"))
}

func TestLintIsReadOnly(t *testing.T) {
	reset()
	out := Lint("# a\n### b")
	uassert.True(t, strings.HasPrefix(out, "0 errors, 1 warning, 0 info\n"))
	uassert.True(t, strings.Contains(out, "line 2: warning PL002"))
	uassert.Equal(t, 0, total)

	out = Lint("# fine\n")
	uassert.Equal(t, "0 errors, 0 warnings, 0 info\nno issues", out)
}

func TestLintRefusesHugeInput(cur realm, t *testing.T) {
	reset()
	uassert.PanicsContains(t, cur, "larger than the "+itoa(maxQueryBytes)+" bytes Lint accepts", func() { Lint(strings.Repeat("a", maxQueryBytes+1)) })
	uassert.NotPanics(t, cur, func() { Lint(strings.Repeat("a", maxQueryBytes)) })
}

func TestCheckRecordsAndRenders(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	out := Check(cross(cur), "[x]()\n\n# a\n### b\n")
	uassert.True(t, strings.HasPrefix(out, "entry 1\n1 error, 1 warning, 0 info"))
	uassert.Equal(t, 1, total)

	testing.SetRealm(testing.NewUserRealm(bob))
	Check(cross(cur), "# fine")
	uassert.Equal(t, 2, total)

	home := Render("")
	uassert.True(t, strings.Contains(home, "Checks recorded: **2**"))
	uassert.True(t, strings.Contains(home, alice.String()))
	uassert.True(t, strings.Contains(home, bob.String()))
	uassert.True(t, strings.Contains(home, "| PL004 | 1 |"))
	pl.AssertClean(t, home)

	e := Render("entry/1")
	uassert.True(t, strings.Contains(e, "PL004"))
	uassert.True(t, strings.Contains(e, "link has an empty destination"))
	pl.AssertClean(t, e)

	missing := Render("entry/99")
	uassert.True(t, strings.Contains(missing, "not on the page"))
}

func TestCheckKeepsOnlyRecentEntries(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 0; i < maxKept+5; i++ {
		Check(cross(cur), "# a")
	}
	uassert.Equal(t, maxKept, entries.Size())
	uassert.Equal(t, maxKept+5, total)
	uassert.True(t, strings.Contains(Render("entry/1"), "not on the page"))
	uassert.True(t, strings.Contains(Render("entry/30"), "# Check 30"))
	pl.AssertClean(t, Render(""))
}

func TestCheckRefusesHugeInput(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "larger than the "+itoa(maxStoreBytes)+" bytes Check accepts", func() { Check(cross(cur), strings.Repeat("a", maxStoreBytes+1)) })
	uassert.Equal(t, 0, total)
}

func TestStoredIssuesAreCapped(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Check(cross(cur), strings.Repeat("[x]()\n", 40))
	page := Render("entry/1")
	uassert.True(t, strings.Contains(page, "40 errors"))
	uassert.True(t, strings.Contains(page, "Only the 15 findings are kept") || strings.Contains(page, "Only the first 15 findings are kept"))
	pl.AssertClean(t, page)
}

// Text that the caller controls must not break out of the report table.
func TestHostileInputCannotBreakThePage(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Check(cross(cur), "[x](javascript:a|b\n\n<script>alert(1)</script>\n\n[y](</r/A b>)")
	page := Render("entry/1")
	pl.AssertNoErrors(t, page)
	uassert.False(t, strings.Contains(page, "<script>"))
	pl.AssertClean(t, Render(""))
}

func TestDemoReportsEachPlantedMistake(t *testing.T) {
	page := Render("demo")
	for _, id := range []string{"PL002", "PL004", "PL007", "PL008", "PL001"} {
		uassert.True(t, strings.Contains(page, "| "+id+" |"), "demo should show "+id)
	}
}

func TestUnknownPath(t *testing.T) {
	uassert.True(t, strings.Contains(Render("zzz"), "No page called"))
	// a path that tries to inject markup stays inside a code span
	out := Render("`<script>`")
	uassert.False(t, strings.Contains(out, "<script>`"+"`"))
	pl.AssertNoErrors(t, out)
}
