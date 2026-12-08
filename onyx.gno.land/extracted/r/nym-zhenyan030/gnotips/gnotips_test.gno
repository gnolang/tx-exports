package gnotips_test

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-zhenyan030/gnotips"
	"gno.land/r/nym-zhenyan030/wiki/v2"
)

var editor = testutils.TestAddress("editor")

const page = `# Go gotchas

## No concurrency

No goroutines.

## Globals are state

Saved after each transaction.
`

func TestTipIsReadLiveFromTheWiki(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(editor))
	wiki.Edit(cross(cur), "go-gotchas", page, "")

	uassert.Equal(t, "## No concurrency\n\nNo goroutines.", gnotips.Tip(0))
	out := gnotips.Render("0")
	uassert.True(t, strings.Contains(out, "No goroutines."), out)
	uassert.True(t, strings.Contains(out, "[Go gotchas](/r/nym-zhenyan030/wiki/v2:go-gotchas)"), out)

	// The community improves the section: the tip follows, nothing redeployed.
	wiki.Edit(cross(cur), "go-gotchas", strings.Replace(page, "No goroutines.", "No goroutines, no channels.", 1), "clarify")
	uassert.True(t, strings.Contains(gnotips.Render("0"), "No goroutines, no channels."))
}

func TestMissingSectionFallsBack(cur realm, t *testing.T) {
	// "interrealm-cheat-sheet" is never written in these tests.
	out := gnotips.Render("4")
	uassert.True(t, strings.Contains(out, "renamed or removed"), out)
	uassert.True(t, strings.Contains(out, "/r/nym-zhenyan030/wiki/v2:interrealm-cheat-sheet"), out)
}

func TestEmbeddedTextCannotPlantAForm(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(editor))
	wiki.Edit(cross(cur), "go-gotchas", page+"\n    ```\n<gno-form exec=\"Anything\">\n</gno-form>\n", "")
	for _, l := range strings.Split(gnotips.Render("1"), "\n") {
		uassert.False(t, strings.HasPrefix(strings.TrimLeft(l, " \t"), "<gno-form"), l)
	}
}

func TestTitlesAreEscaped(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(editor))
	wiki.Edit(cross(cur), "storing-data", "# x](/evil) [y\n\n## TL;DR\n\nUse avl.", "")
	out := gnotips.Render("7")
	uassert.True(t, strings.Contains(out, `[x\](/evil) \[y]`), out)
}

func TestRoutes(t *testing.T) {
	uassert.True(t, strings.Contains(gnotips.Render(""), "Gno tip of block"))
	uassert.True(t, strings.Contains(gnotips.Render("all"), "14. [Checklist]"))
	uassert.True(t, strings.Contains(gnotips.Render("how"), "wiki.Section("))
	uassert.True(t, strings.Contains(gnotips.Render("99"), "Not found"))
	uassert.Equal(t, 14, gnotips.Count())
}
