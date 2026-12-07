package wiki

// Unit tests for pure helpers. Transaction tests live in wiki_x_test.gno
// (package wiki_test), where calls cross in from a simulated user.

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// The admin can hand over the role, and can lock and edit any page.
// testing.SetRealm must be called inline: it changes the realm of the
// calling function's frame.
func TestAdminHandover(cur realm, t *testing.T) {
	adm := testutils.TestAddress("admin")
	next := testutils.TestAddress("next-admin")
	owner := testutils.TestAddress("page-owner")
	admin = adm

	testing.SetRealm(testing.NewUserRealm(adm))
	SetAdmin(cross(cur), next)
	uassert.Equal(t, next, Admin())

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
	uassert.Equal(t, "## Install\n\nrun `make`\n\n### Linux\n\napt", extractSection(body, "install"))
	uassert.Equal(t, "### Linux\n\napt", extractSection(body, "## Linux"))
	uassert.Equal(t, "## Use\n\n```\n## not a heading\n```\n\ndone", extractSection(body, "Use"))
	uassert.Equal(t, "", extractSection(body, "not a heading"))
	uassert.Equal(t, "", extractSection("", "Install"))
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
}

func TestSanitize(t *testing.T) {
	in := "<gno-form exec=\"Revert\">\n  <gno-input name=\"slug\" value=\"x\" />\n</gno-form>\n" +
		"inline `<gno-form>` stays\n" +
		"```\n<gno-form>\n```\n" +
		"<gno-columns>\nkept\n</gno-columns>"
	out := sanitize(in)
	uassert.True(t, strings.HasPrefix(out, "&lt;gno-form exec=\"Revert\">\n  &lt;gno-input"), out)
	uassert.True(t, strings.Contains(out, "&lt;/gno-form>\n"), out)
	uassert.True(t, strings.Contains(out, "inline `<gno-form>` stays"), out)
	// A form tag that starts a line is neutralized even inside code.
	uassert.True(t, strings.Contains(out, "```\n&lt;gno-form>\n```"), out)
	uassert.True(t, strings.Contains(out, "<gno-columns>"), out)
	uassert.True(t, strings.Contains(out, "</gno-columns>"), out)
	uassert.True(t, strings.Contains(sanitize("<GNO-FORM>"), "&lt;GNO-FORM>"))
}

func TestFormAttr(t *testing.T) {
	uassert.Equal(t, "a\\nb &quot;q&quot; &lt;x&gt; &amp;", formAttr("a\nb \"q\" <x> &"))
	uassert.True(t, hasEscapeLookalikes("printf(\"%d\\n\")"))
	uassert.False(t, hasEscapeLookalikes("plain\ntext"))
}

func TestExcerpt(t *testing.T) {
	uassert.Equal(t, "Hello world.", excerpt("# T\n\n```\ncode\n```\n\nHello world.\n\nMore", 100))
	uassert.Equal(t, "abc…", excerpt("abcdef", 3))
	uassert.Equal(t, "", excerpt("# only heading", 10))
}

func TestCodeBlock(t *testing.T) {
	uassert.Equal(t, "```md\nx\n```\n", codeBlock("md", "x"))
	uassert.Equal(t, "````md\n```\n````\n", codeBlock("md", "```"))
}
