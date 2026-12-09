package blog

import (
	"strings"
	"testing"

	"gno.land/p/gnoland/blog/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// testing.SetRealm sets the realm of the frame that calls it, so each test
// calls it directly in its own body and never inside a helper.

func reset(newOwner address) {
	owner = newOwner
	b = &blog.Blog{Title: blogTitle, Prefix: prefix}
}

func TestPublishAndRender(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	reset(alice)

	testing.SetRealm(testing.NewUserRealm(alice))
	AddPost(cross(cur), "first-post", "First post", "Body of the first post.", "2026-12-10T09:00:00Z", "Emmanuel", "gno, build-log")

	uassert.Equal(t, true, PostExists("first-post"))
	uassert.Equal(t, 1, PostCount())
	uassert.Equal(t, alice, Owner())

	home := Render("")
	uassert.Equal(t, true, strings.Contains(home, "First post"))
	uassert.Equal(t, true, strings.Contains(home, "/r/emman442/blog:p/first-post"))

	page := Render("p/first-post")
	uassert.Equal(t, true, strings.Contains(page, "# First post"))
	uassert.Equal(t, true, strings.Contains(page, "Body of the first post."))
	uassert.Equal(t, true, strings.Contains(page, "10 Dec 2026"))
	uassert.Equal(t, true, strings.Contains(Render("t/gno"), "First post"))
	uassert.Equal(t, true, strings.Contains(RenderLastPostsWidget(3), "First post"))
}

func TestOnlyOwnerCanChange(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice2")
	eve := testutils.TestAddress("eve")
	reset(alice)

	testing.SetRealm(testing.NewUserRealm(alice))
	AddPost(cross(cur), "keep", "Keep", "Body.", "2026-12-10T09:00:00Z", "", "")

	testing.SetRealm(testing.NewUserRealm(eve))
	uassert.AbortsContains(t, cur, "only the owner", func() { AddPost(cross(cur), "x", "X", "body", "", "", "") })
	uassert.AbortsContains(t, cur, "only the owner", func() { EditPost(cross(cur), "keep", "Hacked", "body", "", "", "") })
	uassert.AbortsContains(t, cur, "only the owner", func() { RemovePost(cross(cur), "keep") })

	// A realm calling in is not the owner either.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/caller"))
	uassert.AbortsContains(t, cur, "only the owner", func() { AddPost(cross(cur), "y", "Y", "body", "", "", "") })

	uassert.Equal(t, 1, PostCount())
}

func TestEditAndRemove(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice3")
	reset(alice)

	testing.SetRealm(testing.NewUserRealm(alice))
	AddPost(cross(cur), "edit-me", "Old title", "Old body.", "2026-12-10T09:00:00Z", "Emmanuel", "gno")
	EditPost(cross(cur), "edit-me", "New title", "New body.", "", "Emmanuel", "gno")

	home := Render("")
	uassert.Equal(t, false, strings.Contains(home, "Old title"))
	uassert.Equal(t, 1, strings.Count(home, "/r/emman442/blog:p/edit-me"))
	page := Render("p/edit-me")
	uassert.Equal(t, true, strings.Contains(page, "New body."))
	uassert.Equal(t, true, strings.Contains(page, "10 Dec 2026"))

	RemovePost(cross(cur), "edit-me")
	uassert.Equal(t, false, PostExists("edit-me"))
	uassert.Equal(t, 0, PostCount())
}

func TestValidation(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice4")
	reset(alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsContains(t, cur, "slug can only", func() { AddPost(cross(cur), "Has-Upper", "T", "b", "", "", "") })
	uassert.AbortsContains(t, cur, "slug can only", func() { AddPost(cross(cur), "a](http://x", "T", "b", "", "", "") })
	uassert.AbortsContains(t, cur, "slug must be", func() { AddPost(cross(cur), "", "T", "b", "", "", "") })
	uassert.AbortsContains(t, cur, "title must be", func() { AddPost(cross(cur), "ok", "  ", "b", "", "", "") })
	uassert.AbortsContains(t, cur, "body is empty", func() { AddPost(cross(cur), "ok", "T", " ", "", "", "") })
	uassert.AbortsContains(t, cur, "tags can only", func() { AddPost(cross(cur), "ok", "T", "b", "", "", "Bad Tag") })
	uassert.AbortsContains(t, cur, "at most 8 tags", func() { AddPost(cross(cur), "ok", "T", "b", "", "", "a,b,c,d,e,f,g,h,i") })
	uassert.AbortsContains(t, cur, "no post with that slug", func() { EditPost(cross(cur), "missing", "T", "b", "", "", "") })
	uassert.AbortsContains(t, cur, "no post with that slug", func() { RemovePost(cross(cur), "missing") })
	uassert.Equal(t, 0, PostCount())

	AddPost(cross(cur), "dup", "Dup", "body", "2026-12-10T09:00:00Z", "", "")
	uassert.AbortsContains(t, cur, "", func() { AddPost(cross(cur), "dup", "Other", "body", "2026-12-11T09:00:00Z", "", "") })
	uassert.Equal(t, 1, PostCount())
}
