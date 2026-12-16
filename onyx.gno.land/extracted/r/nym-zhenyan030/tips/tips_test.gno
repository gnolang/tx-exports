package tips_test

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-zhenyan030/tips"
	"gno.land/r/nym-zhenyan030/lorekeeper"
)

var (
	editor = testutils.TestAddress("editor")
	boss   = testutils.TestAddress("wiki-admin")
)

// On chain the wiki's admin is the account that deployed it. In this test
// package the wiki is loaded with no signer, so its admin starts as the
// empty address, which is also who calls before any SetRealm. This test
// runs first and hands the role to boss, the way a deployer would hand it
// to another account: offer, then accept.
func TestAdminSetup(cur realm, t *testing.T) {
	lorekeeper.SetAdmin(cross(cur), boss)
	testing.SetRealm(testing.NewUserRealm(boss))
	lorekeeper.AcceptAdmin(cross(cur))
	uassert.Equal(t, boss, lorekeeper.Admin())
}

const page = `# Go gotchas

## No concurrency

No goroutines.

## Globals are state

Saved after each transaction.
`

func TestTipIsReadLiveFromTheWiki(cur realm, t *testing.T) {
	admin := lorekeeper.Admin()
	testing.SetRealm(testing.NewUserRealm(admin))
	lorekeeper.Edit(cross(cur), "go-gotchas", page, "")

	uassert.Equal(t, "## No concurrency\n\nNo goroutines.", strings.TrimSpace(tips.Tip(0)))
	out := tips.Render("0")
	uassert.True(t, strings.Contains(out, "No goroutines."), out)
	uassert.True(t, strings.Contains(out, "[Go gotchas](/r/nym-zhenyan030/lorekeeper:go-gotchas)"), out)

	// The text sits in gnoweb's sandbox for Markdown a realm did not write.
	uassert.True(t, strings.Contains(out, "\n<gno-foreign label=\"From the Lorekeeper wiki: go-gotchas r1\">\n"), out)
	uassert.True(t, strings.Contains(out, "\n</gno-foreign>\n"), out)

	// The community improves the section. The tip keeps showing the revision
	// someone trusted vouched for, and says there is a newer one...
	testing.SetRealm(testing.NewUserRealm(editor))
	lorekeeper.Edit(cross(cur), "go-gotchas", strings.Replace(page, "No goroutines.", "No goroutines, no channels.", 1), "clarify")
	out = tips.Render("0")
	uassert.True(t, strings.Contains(out, "No goroutines."), out)
	uassert.False(t, strings.Contains(out, "no channels"), out)
	uassert.True(t, strings.Contains(out, "Shown: r1, the stable revision"), out)

	// ...until the wiki's admin checks it: then the tip follows, nothing redeployed.
	testing.SetRealm(testing.NewUserRealm(admin))
	lorekeeper.Check(cross(cur), "go-gotchas", 2, "right")
	uassert.True(t, strings.Contains(tips.Render("0"), "No goroutines, no channels."))
}

func TestMissingSectionFallsBack(cur realm, t *testing.T) {
	// "interrealm-cheat-sheet" is never written in these tests.
	out := tips.Render("4")
	uassert.True(t, strings.Contains(out, "no reviewed text right now"), out)
	uassert.True(t, strings.Contains(out, "/r/nym-zhenyan030/lorekeeper:interrealm-cheat-sheet"), out)
}

func TestEmbeddedTextCannotPlantAForm(cur realm, t *testing.T) {
	// Even text the admin vouched for goes through the sanitizer.
	testing.SetRealm(testing.NewUserRealm(lorekeeper.Admin()))
	lorekeeper.Edit(cross(cur), "go-gotchas", page+"\n    ```\n<gno-form exec=\"Anything\">\n</gno-form>\n\n</gno-foreign>\n\n<!-- open", "")
	out := tips.Render("1")
	uassert.True(t, strings.Contains(out, "Saved after each transaction."), out)
	for _, l := range strings.Split(out, "\n") {
		uassert.False(t, strings.HasPrefix(strings.TrimLeft(l, " \t"), "<gno-form"), l)
		uassert.False(t, strings.HasPrefix(strings.TrimLeft(l, " \t"), "<!--"), l)
	}
	// The page text cannot close the sandbox either: one opener, one closer.
	uassert.Equal(t, 1, strings.Count(out, "\n</gno-foreign>"), out)
}

func TestTitlesAreEscaped(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(lorekeeper.Admin()))
	lorekeeper.Edit(cross(cur), "storing-data", "# x](/evil) [y\n\n## TL;DR\n\nUse avl.", "")
	out := tips.Render("7")
	uassert.True(t, strings.Contains(out, `[x\](/evil) \[y]`), out)
}

// The realm's own docs live on the wiki; "about" shows them live, and a tip
// warns when its page is flagged.
func TestAboutAndReviewStatus(cur realm, t *testing.T) {
	uassert.True(t, strings.Contains(tips.Render("about"), "Nobody has written its docs yet"))

	testing.SetRealm(testing.NewUserRealm(editor))
	lorekeeper.Edit(cross(cur), "r.nym-zhenyan030.tips", "# tips\n\n## What it does\n\nShows a tip per block, from [[go-gotchas|the gotchas]].", "")
	out := tips.Render("about")
	uassert.True(t, strings.Contains(out, "Shows a tip per block"), out)
	// Wiki links in embedded text point back at the wiki.
	uassert.True(t, strings.Contains(out, "[the gotchas](/r/nym-zhenyan030/lorekeeper:go-gotchas)"), out)
	uassert.True(t, strings.Contains(out, "/r/nym-zhenyan030/lorekeeper:r.nym-zhenyan030.tips/edit"), out)

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("tip-reader")))
	lorekeeper.Flag(cross(cur), "go-gotchas", lorekeeper.RevisionCount("go-gotchas"), "channels exist now?")
	uassert.True(t, strings.Contains(tips.Render("0"), "Readers flagged r"))
}

func TestRoutes(t *testing.T) {
	uassert.True(t, strings.Contains(tips.Render(""), "Gno tip of block"))
	uassert.True(t, strings.Contains(tips.Render("all"), "14. [Checklist]"))
	uassert.True(t, strings.Contains(tips.Render("how"), "lorekeeper.StableSection("))
	uassert.True(t, strings.Contains(tips.Render("how"), "foreign.ForeignWithLabel("))
	uassert.True(t, strings.Contains(tips.Render("99"), "Not found"))
	uassert.Equal(t, 14, tips.Count())
}
