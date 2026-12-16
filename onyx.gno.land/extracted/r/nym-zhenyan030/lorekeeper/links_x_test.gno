package lorekeeper_test

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-zhenyan030/lorekeeper"
)

var (
	dave = testutils.TestAddress("dave")
	erin = testutils.TestAddress("erin")
)

func TestWikiLinksAndBacklinks(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(dave))
	lorekeeper.Edit(cross(cur), "lk-target", "# Target", "")
	lorekeeper.Edit(cross(cur), "lk-a", "See [[lk-target]] and [[Lk Missing|the missing page]].\n\n```\n[[lk-in-code]]\n```\n\nAlso `[[lk-inline]]` and [[lk-a]].", "")
	lorekeeper.Edit(cross(cur), "lk-b", "Back to [[LK_Target]].", "")

	// Outgoing links: deduplicated, code ignored, self ignored, titles slugified.
	uassert.Equal(t, "lk-target,lk-missing", strings.Join(lorekeeper.Links("lk-a"), ","))
	uassert.Equal(t, "lk-a,lk-b", strings.Join(lorekeeper.Backlinks("lk-target", 0), ","))
	uassert.Equal(t, "lk-a", strings.Join(lorekeeper.Backlinks("lk-missing", 0), ","))
	uassert.Equal(t, "lk-a", strings.Join(lorekeeper.Backlinks("lk-target", 1), ","))

	// Removing a link removes the backlink; putting it back restores it.
	lorekeeper.Edit(cross(cur), "lk-b", "No links now.", "")
	uassert.Equal(t, "lk-a", strings.Join(lorekeeper.Backlinks("lk-target", 0), ","))
	uassert.Equal(t, "", strings.Join(lorekeeper.Links("lk-b"), ","))
	lorekeeper.Revert(cross(cur), "lk-b", 1)
	uassert.Equal(t, "lk-a,lk-b", strings.Join(lorekeeper.Backlinks("lk-target", 0), ","))
	lorekeeper.Edit(cross(cur), "lk-b", "No links now.", "")
	uassert.Equal(t, "lk-a", strings.Join(lorekeeper.Backlinks("lk-target", 0), ","))
	uassert.Equal(t, "lk-a", strings.Join(lorekeeper.Backlinks("lk-target", 1), ","))

	// Rendering: existing pages link to the page, missing ones to the form.
	out := lorekeeper.Render("lk-a")
	uassert.True(t, strings.Contains(out, "[lk-target]("+base+":lk-target)"), "existing link")
	uassert.True(t, strings.Contains(out, "[the missing page ✚]("+base+":_new?slug=lk-missing"), "missing link")
	uassert.True(t, strings.Contains(out, "[[lk-in-code]]"), "code block untouched")
	uassert.True(t, strings.Contains(out, "`[[lk-inline]]`"), "inline code untouched")
	uassert.True(t, strings.Contains(lorekeeper.Render("lk-target"), "**Linked from:** [lk-a]("+base+":lk-a)"), "backlinks listed")

	// A page whose slug is a prefix of another must not pick up its backlinks.
	lorekeeper.Edit(cross(cur), "lk", "Points to [[lk-a]].", "")
	uassert.Equal(t, "", strings.Join(lorekeeper.Backlinks("lk", 0), ","))
	uassert.Equal(t, "lk", strings.Join(lorekeeper.Backlinks("lk-a", 0), ","))
}

func TestWikiLinksSkipFences(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(dave))
	body := "[[lk-f1]]\n~~~\n[[lk-tilde]]\n```\n[[lk-still-tilde]]\n~~~\n[[lk-f2]]\n   ````go\n[[lk-indented]]\n````\n[[lk-f3]] [[lk-f1]]\n```\nunclosed [[lk-unclosed]]"
	lorekeeper.Edit(cross(cur), "lk-fences", body, "")
	uassert.Equal(t, "lk-f1,lk-f2,lk-f3", strings.Join(lorekeeper.Links("lk-fences"), ","))
}

func TestWikiLinkLabelsAreEscaped(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(dave))
	lorekeeper.Edit(cross(cur), "lk-esc", "[[lk-x|<gno-form exec=\"Lock\">]] and [[lk-y|a](evil)]]", "")
	out := lorekeeper.Render("lk-esc")
	uassert.False(t, strings.Contains(out, "<gno-form"), "form tag in label neutralized")
	uassert.True(t, strings.Contains(out, "[&lt;gno-form"), "label shown as text")
}

func TestFork(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(dave))
	lorekeeper.Edit(cross(cur), "fk-src", "# Rules\n\nOne.\nTwo.", "v1")
	lorekeeper.Lock(cross(cur), "fk-src", true)

	// Erin cannot edit the locked page, but can fork it.
	testing.SetRealm(testing.NewUserRealm(erin))
	uassert.AbortsContains(t, cur, "is locked", func() {
		lorekeeper.Edit(cross(cur), "fk-src", "# Rules\n\nOne.\nThree.", "")
	})
	rev := lorekeeper.Fork(cross(cur), "fk-src", "fk-mine")
	uassert.Equal(t, 1, rev)
	uassert.Equal(t, lorekeeper.Page("fk-src"), lorekeeper.Page("fk-mine"))
	uassert.Equal(t, erin, lorekeeper.Creator("fk-mine"))
	from, fromRev := lorekeeper.ForkOf("fk-mine")
	uassert.Equal(t, "fk-src", from)
	uassert.Equal(t, 1, fromRev)
	uassert.Equal(t, "fk-mine", strings.Join(lorekeeper.Forks("fk-src", 0), ","))
	_, _, summary, _, _ := lorekeeper.RevisionInfo("fk-mine", 1)
	uassert.Equal(t, "Fork of fk-src r1", summary)

	lorekeeper.Edit(cross(cur), "fk-mine", "# Rules\n\nOne.\nThree.", "my change")

	uassert.AbortsContains(t, cur, "already exists", func() {
		lorekeeper.Fork(cross(cur), "fk-src", "fk-mine")
	})
	uassert.AbortsContains(t, cur, "does not exist", func() {
		lorekeeper.Fork(cross(cur), "fk-nope", "fk-x")
	})
	uassert.AbortsContains(t, cur, "invalid slug", func() {
		lorekeeper.Fork(cross(cur), "fk-src", "Bad Name")
	})

	page := lorekeeper.Render("fk-mine")
	uassert.True(t, strings.Contains(page, "Forked from [fk-src]"), "fork banner")
	uassert.True(t, strings.Contains(lorekeeper.Render("fk-src"), "**Forks:** [fk-mine]"), "forks listed on original")

	cmp := lorekeeper.Render("fk-mine/compare")
	uassert.True(t, strings.Contains(cmp, "🟥 - Two."), "removed line")
	uassert.True(t, strings.Contains(cmp, "🟩 + Three."), "added line")
	uassert.True(t, strings.Contains(lorekeeper.Render("fk-src/compare"), "Not a fork"), "non-fork compare")

	form := lorekeeper.Render("fk-src/fork")
	uassert.True(t, strings.Contains(form, "<gno-form exec=\"Fork\">"), "fork form")
	uassert.True(t, strings.Contains(form, "name=\"newSlug\""), "new slug input")
}
