package lorekeeper_test

// Transaction tests. They live in an external test package so that each
// call crosses into the wiki realm from a simulated user, exactly like a
// transaction signed in a wallet.

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-zhenyan030/lorekeeper"
)

const base = "/r/nym-zhenyan030/lorekeeper"

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

func TestCreateAndEdit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	rev := lorekeeper.Edit(cross(cur), "hello", "# Hello\n\nFirst version.\n\n", "create")
	uassert.Equal(t, 1, rev)
	uassert.Equal(t, "# Hello\n\nFirst version.", lorekeeper.Source("hello")) // trailing whitespace trimmed
	// Page is the same text, sanitized: the sanitizer frames it with blank
	// lines, so that what an embedder prints around it cannot merge with it.
	uassert.Equal(t, "# Hello\n\nFirst version.", strings.TrimSpace(lorekeeper.Page("hello")))
	uassert.Equal(t, "Hello", lorekeeper.Title("hello"))
	uassert.True(t, lorekeeper.Exists("hello"))

	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(bob))
	rev = lorekeeper.Edit(cross(cur), "hello", "# Hello\n\nSecond version.", "reword")
	uassert.Equal(t, 2, rev)
	uassert.Equal(t, 2, lorekeeper.RevisionCount("hello"))
	uassert.Equal(t, "# Hello\n\nFirst version.", strings.TrimSpace(lorekeeper.PageAt("hello", 1)))

	uassert.Equal(t, alice, lorekeeper.Creator("hello"))
	author, h2, summary, revertOf, ok := lorekeeper.RevisionInfo("hello", 2)
	uassert.True(t, ok)
	uassert.Equal(t, bob, author)
	uassert.Equal(t, "reword", summary)
	uassert.Equal(t, 0, revertOf)
	_, h1, _, _, _ := lorekeeper.RevisionInfo("hello", 1)
	uassert.Equal(t, h1+1, h2)
}

func TestEditValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "invalid slug", func() {
		lorekeeper.Edit(cross(cur), "Bad Slug", "x", "")
	})
	uassert.AbortsContains(t, cur, "invalid slug", func() {
		lorekeeper.Edit(cross(cur), "_llms", "x", "")
	})
	uassert.AbortsContains(t, cur, "body is empty", func() {
		lorekeeper.Edit(cross(cur), "empty", "  \n\n", "")
	})
	uassert.AbortsContains(t, cur, "body exceeds", func() {
		lorekeeper.Edit(cross(cur), "big", strings.Repeat("x", lorekeeper.MaxBody+1), "")
	})
	uassert.AbortsContains(t, cur, "summary exceeds", func() {
		lorekeeper.Edit(cross(cur), "sum", "x", strings.Repeat("s", lorekeeper.MaxSummary+1))
	})

	lorekeeper.Edit(cross(cur), "same", "body", "")
	uassert.AbortsContains(t, cur, "no changes", func() {
		lorekeeper.Edit(cross(cur), "same", "body\n", "")
	})
	uassert.False(t, lorekeeper.Exists("empty"))
}

func TestRevert(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	lorekeeper.Edit(cross(cur), "rev", "good text", "v1")
	testing.SetRealm(testing.NewUserRealm(carol))
	lorekeeper.Edit(cross(cur), "rev", "VANDALISM", "v2")

	testing.SetRealm(testing.NewUserRealm(bob))
	n := lorekeeper.Revert(cross(cur), "rev", 1)
	uassert.Equal(t, 3, n)
	uassert.Equal(t, "good text", lorekeeper.Source("rev"))
	author, _, summary, revertOf, _ := lorekeeper.RevisionInfo("rev", 3)
	uassert.Equal(t, bob, author)
	uassert.Equal(t, 1, revertOf)
	uassert.Equal(t, "Revert to r1", summary)
	// History is kept.
	uassert.Equal(t, "VANDALISM", lorekeeper.SourceAt("rev", 2))

	uassert.AbortsContains(t, cur, "already current", func() {
		lorekeeper.Revert(cross(cur), "rev", 3)
	})
	uassert.AbortsContains(t, cur, "no changes", func() {
		lorekeeper.Revert(cross(cur), "rev", 1)
	})
	uassert.AbortsContains(t, cur, "does not exist", func() {
		lorekeeper.Revert(cross(cur), "rev", 9)
	})
	uassert.AbortsContains(t, cur, "does not exist", func() {
		lorekeeper.Revert(cross(cur), "nope", 1)
	})
}

func TestLock(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	lorekeeper.Edit(cross(cur), "locked", "alice's page", "")

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only the page creator", func() {
		lorekeeper.Lock(cross(cur), "locked", true)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	lorekeeper.Lock(cross(cur), "locked", true)
	uassert.True(t, lorekeeper.IsLocked("locked"))

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "is locked", func() {
		lorekeeper.Edit(cross(cur), "locked", "bob was here", "")
	})
	uassert.AbortsContains(t, cur, "is locked", func() {
		lorekeeper.Revert(cross(cur), "locked", 1)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	lorekeeper.Edit(cross(cur), "locked", "alice can still edit", "")
	lorekeeper.Lock(cross(cur), "locked", false)

	testing.SetRealm(testing.NewUserRealm(bob))
	lorekeeper.Edit(cross(cur), "locked", "bob can edit again", "")
	uassert.Equal(t, 3, lorekeeper.RevisionCount("locked"))
}

func TestAdminGuard(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "only the admin", func() {
		lorekeeper.SetAdmin(cross(cur), bob)
	})
}

// The pages the wiki's own views point at are created by the admin only;
// after that anyone edits them.
func TestReservedPages(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "created by the admin", func() {
		lorekeeper.Edit(cross(cur), "onyx-field-report", "squat", "")
	})
	lorekeeper.Edit(cross(cur), "rs-src", "text", "")
	uassert.AbortsContains(t, cur, "created by the admin", func() {
		lorekeeper.Fork(cross(cur), "rs-src", "welcome")
	})
	testing.SetRealm(testing.NewUserRealm(lorekeeper.Admin()))
	lorekeeper.Edit(cross(cur), "welcome", "# Welcome\n\nStart here.", "seed")
	testing.SetRealm(testing.NewUserRealm(alice))
	lorekeeper.Edit(cross(cur), "welcome", "# Welcome\n\nStart here, then read on.", "reword")
	uassert.Equal(t, lorekeeper.Admin(), lorekeeper.Creator("welcome"))
	uassert.True(t, strings.Contains(lorekeeper.Render(""), "[Start with the welcome page]("+base+":welcome)"))
}

// Unlisting takes a page off the lists and the AI index; it stays readable.
func TestUnlist(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	lorekeeper.Edit(cross(cur), "0-buy-cheap-gnot", "# Buy now\n\nspam", "")
	uassert.True(t, strings.Contains(lorekeeper.Render(""), ":0-buy-cheap-gnot)"))
	uassert.AbortsContains(t, cur, "only the admin", func() {
		lorekeeper.Unlist(cross(cur), "0-buy-cheap-gnot", true)
	})

	testing.SetRealm(testing.NewUserRealm(lorekeeper.Admin()))
	lorekeeper.Unlist(cross(cur), "0-buy-cheap-gnot", true)
	uassert.True(t, lorekeeper.IsUnlisted("0-buy-cheap-gnot"))
	uassert.False(t, strings.Contains(lorekeeper.Render(""), "0-buy-cheap-gnot"), "not on the home page, recent changes included")
	uassert.False(t, strings.Contains(lorekeeper.Render("_llms"), "0-buy-cheap-gnot"), "not in the AI index")
	uassert.True(t, strings.Contains(lorekeeper.Render("0-buy-cheap-gnot"), "The admin unlisted this page"))
	uassert.Equal(t, "0-buy-cheap-gnot", lorekeeper.Slugs(0, 1)[0])
	uassert.AbortsContains(t, cur, "already unlisted", func() {
		lorekeeper.Unlist(cross(cur), "0-buy-cheap-gnot", true)
	})

	lorekeeper.Unlist(cross(cur), "0-buy-cheap-gnot", false)
	uassert.True(t, strings.Contains(lorekeeper.Render("_llms"), ":0-buy-cheap-gnot/raw)"))
	lorekeeper.Unlist(cross(cur), "0-buy-cheap-gnot", true)
}

// Everything a successor realm needs to copy the wiki is readable.
func TestReadOutAPI(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	lorekeeper.Edit(cross(cur), "ro-page", "one <gno-form>", "")
	lorekeeper.Edit(cross(cur), "ro-page", "two", "")
	uassert.Equal(t, "one <gno-form>", lorekeeper.SourceAt("ro-page", 1))
	uassert.Equal(t, "two", lorekeeper.SourceAt("ro-page", 2))
	uassert.Equal(t, "", lorekeeper.SourceAt("ro-page", 3))
	uassert.Equal(t, "", lorekeeper.SourceAt("ro-missing", 1))

	all := lorekeeper.Slugs(0, 1000)
	uassert.Equal(t, lorekeeper.PageCount(), len(all))
	uassert.Equal(t, all[1], lorekeeper.Slugs(1, 1)[0])
	uassert.Equal(t, 0, len(lorekeeper.Slugs(len(all), 10)))
	uassert.Equal(t, 0, len(lorekeeper.Slugs(-1, 10)))
}

func TestEmbedAPI(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	lorekeeper.Edit(cross(cur), "guide", "# Guide\n\n## Install\n\nrun `make`\n\n## Use\n\ndone", "")
	uassert.Equal(t, "## Install\n\nrun `make`", strings.TrimSpace(lorekeeper.Section("guide", "Install")))
	uassert.Equal(t, "", lorekeeper.Section("missing", "Install"))
	uassert.Equal(t, "", lorekeeper.Page("missing"))
	uassert.Equal(t, "missing", lorekeeper.Title("missing"))
}

func TestRender(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	lorekeeper.Edit(cross(cur), "render-me", "# Render Me\n\nline one\nline two", "first")
	testing.SetRealm(testing.NewUserRealm(bob))
	lorekeeper.Edit(cross(cur), "render-me", "# Render Me\n\nline one\nline 2\n\n<gno-form exec=\"Lock\"></gno-form>", "second | with pipe")

	home := lorekeeper.Render("")
	uassert.True(t, strings.Contains(home, "# Lorekeeper"), home)
	uassert.True(t, strings.Contains(home, "[Render Me]("+base+":render-me)"), home)
	uassert.True(t, strings.Contains(home, "## Recent changes"), home)
	// AI assistants are sent to one starting page, from the home page and the index.
	uassert.True(t, strings.Contains(home, "("+base+":ai-context/stable/raw)"), home)
	llms := lorekeeper.Render("_llms")
	uassert.True(t, strings.Contains(llms, "**Start here:** [Gno for AI assistants]("+base+":ai-context/stable/raw)"), llms)
	uassert.True(t, strings.Contains(llms, "`gno_render` the path `gno.land/r/nym-zhenyan030/lorekeeper:<slug>/raw`"), llms)
	// The home page sends builders to the field report; the index tells agents how to report a failure.
	uassert.True(t, strings.Contains(home, "("+base+":onyx-field-report)"), home)
	uassert.True(t, strings.Contains(llms, "sign these with `gno_call`"), llms)

	page := lorekeeper.Render("render-me")
	uassert.True(t, strings.Contains(page, "line 2"), page)
	uassert.True(t, strings.Contains(page, "gno-form exec="), "the tag is shown as text")
	uassert.False(t, strings.Contains(page, "\n<gno-form"), "no live form on a page view")
	uassert.True(t, strings.Contains(page, "History (2)"), page)

	edit := lorekeeper.Render("render-me/edit")
	uassert.True(t, strings.Contains(edit, "<gno-form exec=\"Edit\">"), edit)
	uassert.True(t, strings.Contains(edit, "value=\"# Render Me\\n\\nline one\\nline 2"), edit)
	uassert.True(t, strings.Contains(edit, "readonly=\"true\""), edit)

	hist := lorekeeper.Render("render-me/history")
	uassert.True(t, strings.Contains(hist, "| [r2]("), hist)
	uassert.True(t, strings.Contains(hist, "[+3 −1]("), hist)
	uassert.True(t, strings.Contains(hist, "func=Revert"), hist)
	uassert.True(t, strings.Contains(hist, "second \\| with pipe"), hist)

	diff := lorekeeper.Render("render-me/diff/2")
	uassert.True(t, strings.Contains(diff, "🟥 - line two\n🟩 + line 2"), diff)
	uassert.True(t, strings.Contains(diff, "**+3** added · **−1** removed"), diff)

	uassert.True(t, strings.Contains(lorekeeper.Render("render-me/diff/1/2"), "🟩 + line 2"))
	uassert.True(t, strings.Contains(lorekeeper.Render("render-me/rev/1"), "line two"))
	uassert.True(t, strings.Contains(lorekeeper.Render("render-me/rev/9"), "Revision not found"))
	uassert.True(t, strings.Contains(lorekeeper.Render("render-me/diff/1/1"), "Revision not found"))
	uassert.True(t, strings.Contains(lorekeeper.Render("render-me/raw"), "```markdown\n# Render Me"))
	uassert.True(t, strings.Contains(lorekeeper.Render("nothing-here"), "does not exist yet"))
	uassert.True(t, strings.Contains(lorekeeper.Render("_new?slug=my-page"), "value=\"my-page\""))
	uassert.True(t, strings.Contains(lorekeeper.Render("_llms"), "[Render Me]("+base+":render-me/raw)"))
	uassert.True(t, strings.Contains(lorekeeper.Render("Bad%20Path"), "not a valid page name"))
}

func TestEscapeLookalikeEdit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	lorekeeper.Edit(cross(cur), "code", "# Code\n\n```go\nprintln(\"a\\nb\")\n```", "")
	edit := lorekeeper.Render("code/edit")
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
	lorekeeper.Edit(cross(cur), "big-diff", a.String(), "")
	lorekeeper.Edit(cross(cur), "big-diff", b.String(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	lorekeeper.Edit(cross(cur), "big-diff", "small", "")
}

// Rendering is measured on its own: the node caps a query at 3B gas.
func TestWorstCaseDiffRender(t *testing.T) {
	out := lorekeeper.Render("big-diff/diff/2")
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
	lorekeeper.Edit(cross(cur), "huge", a.String(), "")
	lorekeeper.Edit(cross(cur), "huge", b.String(), "")
	uassert.True(t, strings.Contains(lorekeeper.Render("huge/diff/2"), "too many lines"))
	uassert.True(t, strings.Contains(lorekeeper.Render("huge/history"), "large change"))
}

// The built-in demo draws gnoweb's blocks for real: it is the realm's own
// text, the only place on the wiki where they are not escaped.
func TestMarkdownDemo(t *testing.T) {
	out := lorekeeper.Render("_markdown")
	for _, want := range []string{
		"\n> [!TIP] Optional custom title\n",
		"\n<gno-columns>\n",
		"\n<gno-frame>\n",
		"\n<gno-details summary=\"Click to expand\">\n",
		"<gno-button href=\"/r/nym-zhenyan030/lorekeeper\" label=\"Wiki home\" />",
		"\n<gno-form path=\"_errors\">\n",
		"\n```mermaid\npie showData\n",
	} {
		uassert.True(t, strings.Contains(out, want), want)
	}
	uassert.False(t, strings.Contains(out, "exec="), "the demo form signs nothing")
}

// Retiring the wiki points every page at its successor and refuses writes;
// reading keeps working. It runs last: the tests after it could not write.
func TestZRetire(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	lorekeeper.Edit(cross(cur), "rt-page", "# Kept\n\ntext", "")
	uassert.AbortsContains(t, cur, "only the admin", func() {
		lorekeeper.Retire(cross(cur), "gno.land/r/alice/wiki2")
	})

	testing.SetRealm(testing.NewUserRealm(lorekeeper.Admin()))
	uassert.AbortsContains(t, cur, "must be a realm path", func() {
		lorekeeper.Retire(cross(cur), "https://example.com")
	})
	lorekeeper.Retire(cross(cur), "gno.land/r/alice/wiki2")
	uassert.Equal(t, "gno.land/r/alice/wiki2", lorekeeper.Successor())

	for _, path := range []string{"", "rt-page", "rt-page/history", "_llms"} {
		uassert.True(t, strings.HasPrefix(lorekeeper.Render(path), "> [!WARNING]\n> **This wiki is retired.** It moved to [gno.land/r/alice/wiki2](/r/alice/wiki2)"), path)
	}
	uassert.True(t, strings.Contains(lorekeeper.Render("rt-page"), "text"))
	uassert.Equal(t, "# Kept\n\ntext", lorekeeper.SourceAt("rt-page", 1))

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "this wiki is retired: it moved to gno.land/r/alice/wiki2", func() {
		lorekeeper.Edit(cross(cur), "rt-page", "more", "")
	})
	uassert.AbortsContains(t, cur, "retired", func() {
		lorekeeper.Revert(cross(cur), "hello", 1)
	})
	uassert.AbortsContains(t, cur, "retired", func() {
		lorekeeper.Fork(cross(cur), "rt-page", "rt-fork")
	})
	uassert.AbortsContains(t, cur, "retired", func() {
		lorekeeper.Flag(cross(cur), "rt-page", 1, "x")
	})

	// The admin can reopen it.
	testing.SetRealm(testing.NewUserRealm(lorekeeper.Admin()))
	lorekeeper.Retire(cross(cur), "")
	testing.SetRealm(testing.NewUserRealm(alice))
	lorekeeper.Edit(cross(cur), "rt-page", "# Kept\n\nmore", "")
}
