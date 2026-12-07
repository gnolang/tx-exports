package wiki_test

// Transaction tests. They live in an external test package so that each
// call crosses into the wiki realm from a simulated user, exactly like a
// transaction signed in a wallet.

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-zhenyan030/wiki/v2"
)

const base = "/r/nym-zhenyan030/wiki/v2"

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

func TestCreateAndEdit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	rev := wiki.Edit(cross(cur), "hello", "# Hello\n\nFirst version.\n\n", "create")
	uassert.Equal(t, 1, rev)
	uassert.Equal(t, "# Hello\n\nFirst version.", wiki.Page("hello")) // trailing whitespace trimmed
	uassert.Equal(t, "Hello", wiki.Title("hello"))
	uassert.True(t, wiki.Exists("hello"))

	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(bob))
	rev = wiki.Edit(cross(cur), "hello", "# Hello\n\nSecond version.", "reword")
	uassert.Equal(t, 2, rev)
	uassert.Equal(t, 2, wiki.RevisionCount("hello"))
	uassert.Equal(t, "# Hello\n\nFirst version.", wiki.PageAt("hello", 1))

	uassert.Equal(t, alice, wiki.Creator("hello"))
	author, h2, summary, revertOf, ok := wiki.RevisionInfo("hello", 2)
	uassert.True(t, ok)
	uassert.Equal(t, bob, author)
	uassert.Equal(t, "reword", summary)
	uassert.Equal(t, 0, revertOf)
	_, h1, _, _, _ := wiki.RevisionInfo("hello", 1)
	uassert.Equal(t, h1+1, h2)
}

func TestEditValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "invalid slug", func() {
		wiki.Edit(cross(cur), "Bad Slug", "x", "")
	})
	uassert.AbortsContains(t, cur, "invalid slug", func() {
		wiki.Edit(cross(cur), "_llms", "x", "")
	})
	uassert.AbortsContains(t, cur, "body is empty", func() {
		wiki.Edit(cross(cur), "empty", "  \n\n", "")
	})
	uassert.AbortsContains(t, cur, "body exceeds", func() {
		wiki.Edit(cross(cur), "big", strings.Repeat("x", wiki.MaxBody+1), "")
	})
	uassert.AbortsContains(t, cur, "summary exceeds", func() {
		wiki.Edit(cross(cur), "sum", "x", strings.Repeat("s", wiki.MaxSummary+1))
	})

	wiki.Edit(cross(cur), "same", "body", "")
	uassert.AbortsContains(t, cur, "no changes", func() {
		wiki.Edit(cross(cur), "same", "body\n", "")
	})
	uassert.False(t, wiki.Exists("empty"))
}

func TestRevert(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	wiki.Edit(cross(cur), "rev", "good text", "v1")
	testing.SetRealm(testing.NewUserRealm(carol))
	wiki.Edit(cross(cur), "rev", "VANDALISM", "v2")

	testing.SetRealm(testing.NewUserRealm(bob))
	n := wiki.Revert(cross(cur), "rev", 1)
	uassert.Equal(t, 3, n)
	uassert.Equal(t, "good text", wiki.Page("rev"))
	author, _, summary, revertOf, _ := wiki.RevisionInfo("rev", 3)
	uassert.Equal(t, bob, author)
	uassert.Equal(t, 1, revertOf)
	uassert.Equal(t, "Revert to r1", summary)
	// History is kept.
	uassert.Equal(t, "VANDALISM", wiki.PageAt("rev", 2))

	uassert.AbortsContains(t, cur, "already current", func() {
		wiki.Revert(cross(cur), "rev", 3)
	})
	uassert.AbortsContains(t, cur, "no changes", func() {
		wiki.Revert(cross(cur), "rev", 1)
	})
	uassert.AbortsContains(t, cur, "does not exist", func() {
		wiki.Revert(cross(cur), "rev", 9)
	})
	uassert.AbortsContains(t, cur, "does not exist", func() {
		wiki.Revert(cross(cur), "nope", 1)
	})
}

func TestLock(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	wiki.Edit(cross(cur), "locked", "alice's page", "")

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only the page creator", func() {
		wiki.Lock(cross(cur), "locked", true)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	wiki.Lock(cross(cur), "locked", true)
	uassert.True(t, wiki.IsLocked("locked"))

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "is locked", func() {
		wiki.Edit(cross(cur), "locked", "bob was here", "")
	})
	uassert.AbortsContains(t, cur, "is locked", func() {
		wiki.Revert(cross(cur), "locked", 1)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	wiki.Edit(cross(cur), "locked", "alice can still edit", "")
	wiki.Lock(cross(cur), "locked", false)

	testing.SetRealm(testing.NewUserRealm(bob))
	wiki.Edit(cross(cur), "locked", "bob can edit again", "")
	uassert.Equal(t, 3, wiki.RevisionCount("locked"))
}

func TestAdminGuard(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "only the admin", func() {
		wiki.SetAdmin(cross(cur), bob)
	})
}

func TestRateLimit(cur realm, t *testing.T) {
	testing.SkipHeights(wiki.RateWindow)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("spammer")))
	for i := 0; i < wiki.RateLimit; i++ {
		wiki.Edit(cross(cur), "spam", "v"+strings.Repeat("x", i+1), "")
	}
	uassert.AbortsContains(t, cur, "rate limit", func() {
		wiki.Edit(cross(cur), "spam", "one too many", "")
	})
	testing.SkipHeights(wiki.RateWindow)
	wiki.Edit(cross(cur), "spam", "allowed again", "")
}

func TestEmbedAPI(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	wiki.Edit(cross(cur), "guide", "# Guide\n\n## Install\n\nrun `make`\n\n## Use\n\ndone", "")
	uassert.Equal(t, "## Install\n\nrun `make`", wiki.Section("guide", "Install"))
	uassert.Equal(t, "", wiki.Section("missing", "Install"))
	uassert.Equal(t, "", wiki.Page("missing"))
	uassert.Equal(t, "missing", wiki.Title("missing"))
}

func TestRender(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	wiki.Edit(cross(cur), "render-me", "# Render Me\n\nline one\nline two", "first")
	testing.SetRealm(testing.NewUserRealm(bob))
	wiki.Edit(cross(cur), "render-me", "# Render Me\n\nline one\nline 2\n\n<gno-form exec=\"Lock\"></gno-form>", "second | with pipe")

	home := wiki.Render("")
	uassert.True(t, strings.Contains(home, "# Commonplace"), home)
	uassert.True(t, strings.Contains(home, "[Render Me]("+base+":render-me)"), home)
	uassert.True(t, strings.Contains(home, "## Recent changes"), home)

	page := wiki.Render("render-me")
	uassert.True(t, strings.Contains(page, "line 2"), page)
	uassert.True(t, strings.Contains(page, "&lt;gno-form"), "page content must be sanitized")
	uassert.False(t, strings.Contains(page, "<gno-form"), "no live form on a page view")
	uassert.True(t, strings.Contains(page, "History (2)"), page)

	edit := wiki.Render("render-me/edit")
	uassert.True(t, strings.Contains(edit, "<gno-form exec=\"Edit\">"), edit)
	uassert.True(t, strings.Contains(edit, "value=\"# Render Me\\n\\nline one\\nline 2"), edit)
	uassert.True(t, strings.Contains(edit, "readonly=\"true\""), edit)

	hist := wiki.Render("render-me/history")
	uassert.True(t, strings.Contains(hist, "| [r2]("), hist)
	uassert.True(t, strings.Contains(hist, "[+3 −1]("), hist)
	uassert.True(t, strings.Contains(hist, "func=Revert"), hist)
	uassert.True(t, strings.Contains(hist, "second \\| with pipe"), hist)

	diff := wiki.Render("render-me/diff/2")
	uassert.True(t, strings.Contains(diff, "🟥 - line two\n🟩 + line 2"), diff)
	uassert.True(t, strings.Contains(diff, "**+3** added · **−1** removed"), diff)

	uassert.True(t, strings.Contains(wiki.Render("render-me/diff/1/2"), "🟩 + line 2"))
	uassert.True(t, strings.Contains(wiki.Render("render-me/rev/1"), "line two"))
	uassert.True(t, strings.Contains(wiki.Render("render-me/rev/9"), "Revision not found"))
	uassert.True(t, strings.Contains(wiki.Render("render-me/diff/1/1"), "Revision not found"))
	uassert.True(t, strings.Contains(wiki.Render("render-me/raw"), "```markdown\n# Render Me"))
	uassert.True(t, strings.Contains(wiki.Render("nothing-here"), "does not exist yet"))
	uassert.True(t, strings.Contains(wiki.Render("_new?slug=my-page"), "value=\"my-page\""))
	uassert.True(t, strings.Contains(wiki.Render("_llms"), "[Render Me]("+base+":render-me/raw)"))
	uassert.True(t, strings.Contains(wiki.Render("Bad%20Path"), "not a valid page name"))
}

func TestEscapeLookalikeEdit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	wiki.Edit(cross(cur), "code", "# Code\n\n```go\nprintln(\"a\\nb\")\n```", "")
	edit := wiki.Render("code/edit")
	uassert.True(t, strings.Contains(edit, "literal `\\n`"), edit)
	uassert.True(t, strings.Contains(edit, "### Current source"), edit)
}

// A worst-case diff (two unrelated pages at the size limit) must still render.
func TestWorstCaseDiff(cur realm, t *testing.T) {
	var a, b strings.Builder
	for i := 0; i < 245; i++ {
		a.WriteString("old line number " + strings.Repeat("a", 20) + "\n")
		b.WriteString("new line number " + strings.Repeat("b", 20) + "\n")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	wiki.Edit(cross(cur), "big-diff", a.String(), "")
	wiki.Edit(cross(cur), "big-diff", b.String(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	wiki.Edit(cross(cur), "big-diff", "small", "")
}

// Rendering is measured on its own: the node caps a query at 3B gas.
func TestWorstCaseDiffRender(t *testing.T) {
	out := wiki.Render("big-diff/diff/2")
	uassert.True(t, strings.Contains(out, "**+245** added"), out[:300])
}

// A rewrite that exceeds linediff.MaxLines degrades to a notice.
func TestTooLargeDiff(cur realm, t *testing.T) {
	var a, b strings.Builder
	for i := 0; i < 300; i++ {
		a.WriteString("a" + strings.Repeat("x", 10) + "\n")
		b.WriteString("b" + strings.Repeat("y", 10) + "\n")
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	wiki.Edit(cross(cur), "huge", a.String(), "")
	wiki.Edit(cross(cur), "huge", b.String(), "")
	uassert.True(t, strings.Contains(wiki.Render("huge/diff/2"), "too many lines"))
	uassert.True(t, strings.Contains(wiki.Render("huge/history"), "large change"))
}
