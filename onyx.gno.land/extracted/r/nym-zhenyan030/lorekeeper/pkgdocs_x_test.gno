package lorekeeper_test

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-zhenyan030/lorekeeper"
)

// Fresh addresses, so the rate limit counted for the other tests' users
// does not get in the way.
var (
	owner    = testutils.TestAddress("ns-owner")
	stranger = testutils.TestAddress("stranger")
	reader   = testutils.TestAddress("reader")
)

func TestPkgSlugMapping(t *testing.T) {
	uassert.Equal(t, "r.alice.app", lorekeeper.PkgSlug("gno.land/r/alice/app"))
	uassert.Equal(t, "r.alice.app", lorekeeper.PkgSlug("r/alice/app"))
	uassert.Equal(t, "p.alice.lib.v0", lorekeeper.PkgSlug("gno.land/p/alice/lib/v0"))
	uassert.Equal(t, "r.g1abc.store_v1", lorekeeper.PkgSlug("gno.land/r/g1abc/store_v1"))
	uassert.Equal(t, "r.nym-zhenyan030.lorekeeper", lorekeeper.PkgSlug("gno.land/r/nym-zhenyan030/lorekeeper"))

	for _, bad := range []string{
		"gno.land/r/alice", // namespace only
		"gno.land/x/alice/app",
		"r/alice//app",
		"r/alice/app/",
		"r/Alice/app",
		"r/alice/_app",
		"r/alice/a.b",
		"r/alice/app?x",
		"alice/app",
		"",
		"r/" + strings.Repeat("a", 130) + "/x",
	} {
		uassert.Equal(t, "", lorekeeper.PkgSlug(bad), bad)
	}

	uassert.Equal(t, "gno.land/r/alice/app", lorekeeper.PkgPath("r.alice.app"))
	uassert.Equal(t, "", lorekeeper.PkgPath("alice-app"))
	uassert.True(t, lorekeeper.IsValidSlug("r.alice.app"))
	uassert.False(t, lorekeeper.IsValidSlug("r.alice"))
	uassert.False(t, lorekeeper.IsValidSlug("x.alice.app"))
}

func TestPkgDocsAnyoneCanWrite(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(stranger))
	lorekeeper.Edit(cross(cur), "r.alice.app", "# Alice's app\n\n## How to use it\n\nCall `Do`.", "start docs")
	lorekeeper.Edit(cross(cur), "pd-guide", "Use [[gno.land/r/alice/app]] or [[r/alice/app|the app]].", "")

	uassert.Equal(t, "pd-guide", strings.Join(lorekeeper.Backlinks("r.alice.app", 0), ","))
	uassert.Equal(t, "## How to use it\n\nCall `Do`.", strings.TrimSpace(lorekeeper.DocSection("gno.land/r/alice/app", "How to use it")))
	uassert.Equal(t, "# Alice's app\n\n## How to use it\n\nCall `Do`.", strings.TrimSpace(lorekeeper.Doc("gno.land/r/alice/app")))
	uassert.Equal(t, "", lorekeeper.Doc("gno.land/r/alice/other"))
	uassert.Equal(t, "", lorekeeper.Doc("not a path"))
	uassert.Equal(t, base+":r.alice.app", lorekeeper.DocURL("gno.land/r/alice/app"))

	guide := lorekeeper.Render("pd-guide")
	uassert.True(t, strings.Contains(guide, "[gno.land/r/alice/app]("+base+":r.alice.app)"), guide)
	uassert.True(t, strings.Contains(guide, "[the app]("+base+":r.alice.app)"), guide)

	page := lorekeeper.Render("r.alice.app")
	uassert.True(t, strings.Contains(page, "Community docs for `gno.land/r/alice/app`"), page)
	uassert.True(t, strings.Contains(page, "[open it](/r/alice/app)"), page)
	uassert.True(t, strings.Contains(page, "func=Claim"), page)
	uassert.True(t, strings.Contains(page, "lorekeeper.Doc(\"gno.land/r/alice/app\")"), page)

	// The creator of a package docs page does not own it: no squatting.
	uassert.AbortsContains(t, cur, "only the maintainer", func() {
		lorekeeper.Lock(cross(cur), "r.alice.app", true)
	})

	home := lorekeeper.Render("")
	uassert.True(t, strings.Contains(home, "## Realm & package docs"), home)
	uassert.True(t, strings.Contains(home, "[r/alice/app — Alice's app]("+base+":r.alice.app)"), home)
	uassert.True(t, strings.Contains(lorekeeper.Render("_docs"), "r/alice/app"))
	uassert.True(t, strings.Contains(lorekeeper.Render("_docs?path=gno.land/r/alice/app"), "Call `Do`"))
}

func TestClaimRequiresNamespaceOwner(cur realm, t *testing.T) {
	path := "gno.land/r/" + owner.String() + "/app"
	slug := lorekeeper.PkgSlug(path)

	missing := lorekeeper.Render("_docs?path=" + path)
	uassert.True(t, strings.Contains(missing, "Nobody has documented"), missing)
	uassert.True(t, strings.Contains(missing, "func=Claim"), missing)
	uassert.True(t, strings.Contains(lorekeeper.Render("_new?path="+path), "## What it does"))
	// The template asks for what failed calls on Onyx most often got wrong.
	uassert.True(t, strings.Contains(lorekeeper.Render("_new?path="+path), "| Function | Arguments | Send coins? | Who can call | Gas wanted | Storage deposit |"))

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "only the owner of the namespace", func() {
		lorekeeper.Claim(cross(cur), path)
	})
	uassert.AbortsContains(t, cur, "invalid package path", func() {
		lorekeeper.Claim(cross(cur), "gno.land/r/nope")
	})
	// An unregistered name is owned by nobody.
	uassert.AbortsContains(t, cur, "only the owner of the namespace", func() {
		lorekeeper.Claim(cross(cur), "gno.land/r/no-such-user-xyz/app")
	})

	// The owner of a personal-address namespace claims a page that does not
	// exist yet: it is created from the template.
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.Equal(t, slug, lorekeeper.Claim(cross(cur), path))
	uassert.Equal(t, owner, lorekeeper.Maintainer(slug))
	uassert.True(t, strings.Contains(lorekeeper.Page(slug), "**Package:** `"+path+"`"))
	uassert.True(t, strings.Contains(lorekeeper.Page(slug), "## What it does"))
	uassert.True(t, strings.Contains(lorekeeper.Page(slug), "[[onyx-field-report]]") || strings.Contains(lorekeeper.Page(slug), "onyx-field-report"))
	uassert.Equal(t, "app", lorekeeper.Title(slug))
	uassert.AbortsContains(t, cur, "already maintain", func() {
		lorekeeper.Claim(cross(cur), path)
	})

	page := lorekeeper.Render(slug)
	uassert.True(t, strings.Contains(page, "✅ Maintained by"), page)
	uassert.False(t, strings.Contains(page, "func=Claim"), page)

	// Anyone edits; only the maintainer locks, and can still edit when locked.
	testing.SetRealm(testing.NewUserRealm(stranger))
	lorekeeper.Edit(cross(cur), slug, "# app\n\nA stranger's improvement.", "")
	uassert.AbortsContains(t, cur, "only the maintainer", func() {
		lorekeeper.Lock(cross(cur), slug, true)
	})

	testing.SetRealm(testing.NewUserRealm(owner))
	lorekeeper.Lock(cross(cur), slug, true)
	lorekeeper.Edit(cross(cur), slug, "# app\n\nThe maintainer's version.", "")

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "is locked", func() {
		lorekeeper.Edit(cross(cur), slug, "# app\n\nvandalism", "")
	})
	uassert.True(t, strings.Contains(lorekeeper.Render(slug), "Only its maintainer and the admin"))
}

// A namespace owner can take over docs that someone else started.
func TestClaimExistingPage(cur realm, t *testing.T) {
	path := "gno.land/p/" + owner.String() + "/lib"
	slug := lorekeeper.PkgSlug(path)

	testing.SetRealm(testing.NewUserRealm(stranger))
	lorekeeper.Edit(cross(cur), slug, "# lib\n\nNotes by a user.", "")

	testing.SetRealm(testing.NewUserRealm(owner))
	lorekeeper.Claim(cross(cur), path)
	uassert.Equal(t, owner, lorekeeper.Maintainer(slug))
	uassert.Equal(t, stranger, lorekeeper.Creator(slug))
	uassert.Equal(t, "# lib\n\nNotes by a user.", lorekeeper.Source(slug)) // text untouched
	uassert.Equal(t, 1, lorekeeper.RevisionCount(slug))
}
