package lorekeeper

// Unit tests for pure helpers. Transaction tests live in wiki_x_test.gno
// (package wiki_test), where calls cross in from a simulated user.

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-zhenyan030/linediff"
)

// The admin can hand over the role, and can lock and edit any page.
// testing.SetRealm must be called inline: it changes the realm of the
// calling function's frame.
func TestAdminHandover(cur realm, t *testing.T) {
	adm := testutils.TestAddress("admin")
	next := testutils.TestAddress("next-admin")
	owner := testutils.TestAddress("page-owner")
	admin = adm

	// The role is offered first: nothing changes until the other address
	// accepts, so a mistyped address cannot lose it.
	testing.SetRealm(testing.NewUserRealm(adm))
	SetAdmin(cross(cur), next)
	uassert.Equal(t, adm, Admin())
	uassert.Equal(t, next, OfferedAdmin())
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsContains(t, cur, "not offered to you", func() {
		AcceptAdmin(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(next))
	AcceptAdmin(cross(cur))
	uassert.Equal(t, next, Admin())
	uassert.Equal(t, address(""), OfferedAdmin())
	testing.SetRealm(testing.NewUserRealm(adm))
	uassert.AbortsContains(t, cur, "only the admin", func() {
		SetAdmin(cross(cur), adm)
	})

	testing.SetRealm(testing.NewUserRealm(owner))
	Edit(cross(cur), "admin-test", "owner's page", "")

	testing.SetRealm(testing.NewUserRealm(next))
	Lock(cross(cur), "admin-test", true)
	Edit(cross(cur), "admin-test", "admin edit", "")
	uassert.True(t, IsLocked("admin-test"))
	uassert.Equal(t, owner, Creator("admin-test"))

	uassert.AbortsContains(t, cur, "invalid address", func() {
		SetAdmin(cross(cur), address("not-an-address"))
	})
}

func TestSlugRules(t *testing.T) {
	good := []string{"a", "gno-101", "interrealm-v2", "x9", strings.Repeat("a", MaxSlug)}
	bad := []string{"", "-a", "A", "a_b", "a/b", "a--b", "_new", "é", strings.Repeat("a", MaxSlug+1)}
	for _, s := range good {
		uassert.True(t, IsValidSlug(s), s)
	}
	for _, s := range bad {
		uassert.False(t, IsValidSlug(s), s)
	}
}

func TestExtractSection(t *testing.T) {
	body := "# Guide\n\nintro\n\n## Install\n\nrun `make`\n\n### Linux\n\napt\n\n## Use\n\n```\n## not a heading\n```\n\ndone"
	uassert.Equal(t, "## Install\n\nrun `make`\n\n### Linux\n\napt", extractSection(body, "install", 0))
	uassert.Equal(t, "### Linux\n\napt", extractSection(body, "## Linux", 0))
	uassert.Equal(t, "## Use\n\n```\n## not a heading\n```\n\ndone", extractSection(body, "Use", 0))
	uassert.Equal(t, "", extractSection(body, "not a heading", 0))
	uassert.Equal(t, "", extractSection("", "Install", 0))
	// With a level, a heading of another level with the same text is skipped.
	dup := "## Same\n\nwrong\n\n### Same\n\nright"
	uassert.Equal(t, "### Same\n\nright", extractSection(dup, "Same", 3))
	uassert.Equal(t, "## Same\n\nwrong\n\n### Same\n\nright", extractSection(dup, "Same", 0))
}

func TestAdminUnlockStopsRelock(cur realm, t *testing.T) {
	adm := testutils.TestAddress("unlock-admin")
	squatter := testutils.TestAddress("squatter")
	admin = adm

	testing.SetRealm(testing.NewUserRealm(squatter))
	Edit(cross(cur), "squatted", "spam", "")
	Lock(cross(cur), "squatted", true)
	uassert.AbortsContains(t, cur, "already locked", func() {
		Lock(cross(cur), "squatted", true)
	})

	testing.SetRealm(testing.NewUserRealm(adm))
	Lock(cross(cur), "squatted", false)

	testing.SetRealm(testing.NewUserRealm(squatter))
	uassert.AbortsContains(t, cur, "only the admin can lock it again", func() {
		Lock(cross(cur), "squatted", true)
	})
	uassert.False(t, IsLocked("squatted"))

	testing.SetRealm(testing.NewUserRealm(adm))
	Lock(cross(cur), "squatted", true)
	uassert.True(t, IsLocked("squatted"))
}

func TestTitleOf(t *testing.T) {
	uassert.Equal(t, "Real", titleOf("s", "```\n# Fake\n```\n# Real"))
	uassert.Equal(t, "s", titleOf("s", "## Only h2"))
	// A title is cut, on a character boundary.
	long := titleOf("s", "# "+strings.Repeat("é", 9000))
	uassert.Equal(t, strings.Repeat("é", maxTitle/2)+"…", long)
	uassert.Equal(t, "aé…", cutText("aéé", 4))
	uassert.Equal(t, "aé…", cutText("aééé", 3))
}

// finishBody is the last check before text is displayed: whatever came
// before it, no line may start with a form tag.
func TestFinishBody(t *testing.T) {
	in := "<gno-form exec=\"Revert\">\n  <gno-input name=\"slug\" value=\"x\" />\n</gno-form>\n" +
		"text <gno-form> mid-line stays\n" +
		"```\n<gno-form>\n```\n" +
		"\t<GNO-FORM>"
	out := finishBody(in, nil)
	uassert.True(t, strings.HasPrefix(out, "&lt;gno-form exec=\"Revert\">\n  &lt;gno-input"), out)
	uassert.True(t, strings.Contains(out, "&lt;/gno-form>\n"), out)
	uassert.True(t, strings.Contains(out, "text <gno-form> mid-line stays"), out)
	// A form tag that starts a line is neutralized even inside code.
	uassert.True(t, strings.Contains(out, "```\n&lt;gno-form>\n```"), out)
	uassert.True(t, strings.HasSuffix(out, "\t&lt;GNO-FORM>"), out)

	// Any other gno tag may start a line only in a fence that is sure to be
	// one: not indented, and with no line starting with "<" since the last
	// blank line.
	for in, want := range map[string]string{
		"```\n<gno-columns>\n</gno-columns>\n```":      "```\n<gno-columns>\n</gno-columns>\n```",
		" ```\n<gno-columns>\n ```":                     " ```\n<gno-columns>\n ```",
		"text\n```\n<gno-details>\n```":                 "text\n```\n<gno-details>\n```",
		"- a\n  ```\n<gno-details>\n":                   "- a\n  ```\n&lt;gno-details>\n",
		"\t```\n<gno-details>\n":                        "\t```\n&lt;gno-details>\n",
		"<div>\n```\n\n<GNO-Details>\n</gno-details>":   "<div>\n```\n\n&lt;GNO-Details>\n&lt;/gno-details>",
		"<div>\n\n```\n<gno-details>\n```":             "<div>\n\n```\n<gno-details>\n```",
		"```\n<b>\n```\n```\n<gno-frame>\n```":          "```\n<b>\n```\n```\n&lt;gno-frame>\n```",
		"<gno-details summary=\"x\">\ntext <gno-frame>": "&lt;gno-details summary=\"x\">\ntext <gno-frame>",
		"```\n<gnome>\n<gno>\n```\n<gnome>":             "```\n<gnome>\n<gno>\n```\n<gnome>",
	} {
		uassert.Equal(t, want, finishBody(in, nil))
	}

	// The sanitizer's backslash before a bracket comes out of inline code
	// where the author typed none, and stays everywhere else.
	typed := map[string]bool{"`[]string`": true, "`m[k]`": true, "`[a-z]`": true}
	uassert.Equal(t, "use `[]string` and `m[k]`, not a\\[0\\] or `\\[other\\]`",
		finishBody("use `\\[\\]string` and `m\\[k\\]`, not a\\[0\\] or `\\[other\\]`", typed))
	uassert.Equal(t, "```\nre := `\\[a-z\\]`\n```", finishBody("```\nre := `\\[a-z\\]`\n```", typed))
}

// What a page shows is what its author typed: sanitizing must not change
// how code reads.
func TestRenderBodyKeepsCodeReadable(t *testing.T) {
	for _, s := range []string{
		"Use `[]string` and `map[string]int`, then `a[0]`.",
		"A backslash the author typed stays: `\\[x\\]` and `\\n`.",
		"```go\nvar a []string = m[k] // \\[kept\\]\n```",
		"| type | zero |\n|---|---|\n| `[]int` | `nil` |",
		"- item with `x[1]`\n- [a link](/r/demo/app)",
	} {
		uassert.Equal(t, s, strings.TrimSpace(renderBody(s)))
	}
	// Outside code a bracket is escaped: it shows the same and binds to nothing.
	uassert.Equal(t, "see \\[x\\] and a\\[0\\]", strings.TrimSpace(renderBody("see [x] and a[0]")))
	// A page cannot draw the alert boxes the wiki uses for its own warnings.
	uassert.False(t, strings.Contains(renderBody("> [!WARNING]\n> This page is locked."), "> [!"))
}

func TestCodeSpans(t *testing.T) {
	// A run of n backticks is closed by the next run of exactly n.
	uassert.Equal(t, 0, len(codeSpans("no code")))
	line := "a `b` c ``d ` e`` f ` g"
	s := codeSpans(line)
	uassert.Equal(t, 2, len(s))
	uassert.Equal(t, "`b`", line[s[0][0]:s[0][1]])
	uassert.Equal(t, "``d ` e``", line[s[1][0]:s[1][1]])
	// Unmatched runs open nothing.
	uassert.Equal(t, 0, len(codeSpans("``` `` `")))
}

func TestReplaceWikiLinks(t *testing.T) {
	up := func(slug, label string) string { return "<" + slug + "|" + label + ">" }
	uassert.Equal(t, "see <a-b|A b> and <c|see>", replaceWikiLinks("see [[A b]] and [[c|see]]", up))
	uassert.Equal(t, "`[[a]]` <b|b> ``[[c]]``", replaceWikiLinks("`[[a]]` [[b]] ``[[c]]``", up))
	// The innermost "[[" is the one a "]]" closes; bad targets are left alone.
	uassert.Equal(t, "[[[[<a|a>", replaceWikiLinks("[[[[[[a]]", up))
	uassert.Equal(t, "[[Not/a slug!]] [[", replaceWikiLinks("[[Not/a slug!]] [[", up))
}

func TestFormAttr(t *testing.T) {
	uassert.Equal(t, "a\\nb &quot;q&quot; &lt;x&gt; &amp;", formAttr("a\nb \"q\" <x> &"))
	uassert.True(t, hasEscapeLookalikes("printf(\"%d\\n\")"))
	uassert.False(t, hasEscapeLookalikes("plain\ntext"))
	uassert.False(t, hasEscapeLookalikes("a\\\\b n\\"))
	uassert.True(t, hasEscapeLookalikes("tab\\there"))
	uassert.Equal(t, "plain text", formAttr("plain text"))
	uassert.Equal(t, "a\\tb", formAttr("a\tb"))
	uassert.Equal(t, 3, longestRun("a``b```c`", '`'))
	uassert.Equal(t, 0, longestRun("", '`'))
}

func TestExcerpt(t *testing.T) {
	uassert.Equal(t, "Hello world.", excerpt("# T\n\n```\ncode\n```\n\nHello world.\n\nMore", 100))
	uassert.Equal(t, "abc…", excerpt("abcdef", 3))
	uassert.Equal(t, "", excerpt("# only heading", 10))
	// Lists show the text of the first paragraph, not its Markdown.
	uassert.Equal(t, "Use gnokey, the error lookup, read Glossary and realm-security: a[0] stays.",
		excerpt("Use `gnokey`, the [error **lookup**](/r/x:_errors), read [[glossary|Glossary]] and [[realm-security]]: a[0] stays.", 200))
	uassert.Equal(t, "open [bracket and [[link", plainLine("open [bracket and [[link"))
}

func TestCodeBlock(t *testing.T) {
	uassert.Equal(t, "```md\nx\n```\n", codeBlock("md", "x"))
	uassert.Equal(t, "````md\n```\n````\n", codeBlock("md", "```"))
}

// scanLines is the one loop that reads a whole body: every other function
// that needs lines, links, headings or fenced code builds on it.
func TestScanLines(t *testing.T) {
	body := "# T\n\ntext [[a]] and `x[1]`\n```go\n[[in-code]]\n<gno-form>\n```\n  <gno-form>\nplain\n~~~\n# not a heading\n~~~\n## H2 \\[x\\]"

	// Every line outside fenced code, fence lines left out.
	var got []string
	scanLines(body, 0, func(s, e, _ int) bool {
		got = append(got, body[s:e])
		return true
	})
	uassert.Equal(t, "# T||text [[a]] and `x[1]`|  <gno-form>|plain|## H2 \\[x\\]", strings.Join(got, "|"))

	// Only the lines that carry a wanted mark, with all their marks.
	marks := map[string]int{}
	scanLines(body, markTag|markLink|markHead, func(s, e, m int) bool {
		marks[body[s:e]] = m
		return true
	})
	uassert.Equal(t, 5, len(marks))
	uassert.Equal(t, markHead, marks["# T"])
	uassert.Equal(t, markOpen|markLink|markClose|markTick, marks["text [[a]] and `x[1]`"])
	uassert.Equal(t, markTag, marks["  <gno-form>"])
	uassert.Equal(t, markTag|markCode|markSure, marks["<gno-form>"], "a tag line inside code is still reported")
	uassert.Equal(t, markHead|markOpen|markClose|markSlash, marks["## H2 \\[x\\]"])

	// fn stops the walk.
	n := 0
	scanLines(body, 0, func(_, _, _ int) bool {
		n++
		return n < 2
	})
	uassert.Equal(t, 2, n)

	// A fence that never closes runs to the end; "a[b[[" needs both
	// brackets side by side to count as a link.
	n = 0
	scanLines("a [x] [y]\n```\n[[a]]\n[[b]]", markLink, func(_, _, _ int) bool {
		n++
		return true
	})
	uassert.Equal(t, 0, n)

	// An empty body is one empty line.
	n = 0
	scanLines("", 0, func(s, e, m int) bool {
		n++
		uassert.Equal(t, 0, s+e+m)
		return true
	})
	uassert.Equal(t, 1, n)
}

func TestToSlug(t *testing.T) {
	for in, want := range map[string]string{
		"page-name":            "page-name",
		"Some Title":           "some-title",
		"  a__b  c ":           "a-b-c",
		"abc-":                 "abc",
		"-abc":                 "abc",
		"a--b":                 "a-b",
		"bad!":                 "",
		"":                     "",
		"gno.land/r/alice/app": "r.alice.app",
	} {
		uassert.Equal(t, want, toSlug(in), in)
	}
}

// The backlink list of a page is one string. A link that goes away keeps
// its line, so unlinking never frees storage, and linking again does not
// add any.
func TestInboundList(t *testing.T) {
	get := func() string {
		s, _ := inbound.Get("in-target").(string)
		return s
	}
	setInbound("in-target", "ab", false) // never linked: nothing stored
	uassert.Equal(t, "", get())
	setInbound("in-target", "ab", true)
	setInbound("in-target", "a", true)
	setInbound("in-target", "b", true)
	setInbound("in-target", "a", true) // already there
	uassert.Equal(t, "+ab\n+a\n+b\n", get())
	uassert.Equal(t, "ab,a,b", strings.Join(Backlinks("in-target", 0), ","))
	uassert.Equal(t, "ab,a", strings.Join(Backlinks("in-target", 2), ","))

	// "a" is a suffix of nothing and a prefix of "ab": only its own line turns.
	setInbound("in-target", "a", false)
	setInbound("in-target", "b", false)
	uassert.Equal(t, "+ab\n-a\n-b\n", get())
	uassert.Equal(t, "ab", strings.Join(Backlinks("in-target", 0), ","))
	size := len(get())

	setInbound("in-target", "b", true)
	uassert.Equal(t, "+ab\n-a\n+b\n", get())
	uassert.Equal(t, size, len(get()))
	uassert.Equal(t, 0, len(Backlinks("in-nothing", 0)))
}

// changeStats must count what linediff.ChangeStats counts.
func TestChangeStats(t *testing.T) {
	long := strings.Repeat("line\n", 30)
	big := ""
	for i := 0; i < 200; i++ {
		big += "row " + strconv.Itoa(i) + "\n"
	}
	cases := [][2]string{
		{"a\nb\nc", "a\nb\nc\nd"},
		{"a\nb\nc", "a\nB\nc"},
		{"a\nb\nc", "gone"},
		{"a\nb\nc\n", "a\nc\n"},
		{"a\nb\nc", "x\na\nb\nc"},
		{"same start\nab", "same start\nabc"},
		{"xb\nend", "yb\nend"},
		{long + "tail", long + "new\ntail"},
		{long + "x\n" + long, long + "y\nz\n" + long},
		{"a\n\n\nb", "a\n\nb"},
		{"one line", "another"},
		{big, "# rewritten\n\nall new"},
		{big, strings.ReplaceAll(big, "row 7\n", "row seven\n")},
	}
	for _, c := range cases {
		wantAdd, wantDel, err := linediff.ChangeStats(c[0], c[1], statsMaxLines)
		if err != nil {
			wantAdd, wantDel = -1, -1
		}
		add, del := changeStats(c[0], c[1])
		uassert.Equal(t, wantAdd, add, "added: "+cutText(c[0], 30)+" -> "+cutText(c[1], 30))
		uassert.Equal(t, wantDel, del, "removed: "+cutText(c[0], 30)+" -> "+cutText(c[1], 30))
	}
	uassert.Equal(t, "a||b", strings.Join(splitLines("a\n\nb\n"), "|"))
	uassert.Equal(t, 0, len(splitLines("")))
	uassert.Equal(t, 1, len(splitLines("\n")))
}
