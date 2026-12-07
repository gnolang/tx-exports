package ariadne

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestFollowAndUnfollow(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	resetRegistry(alice, alice)
	family := "gno.land/p/nt/avl"

	// Alice follows
	testing.SetRealm(testing.NewUserRealm(alice))
	Follow(cross(cur), family)
	uassert.Equal(t, 1, followerCount(family))

	// Idempotent
	Follow(cross(cur), family)
	uassert.Equal(t, 1, followerCount(family), "double follow stays at 1")

	// Inverse index
	jsonStr := Following(alice.String())
	if !strings.Contains(jsonStr, family) {
		t.Errorf("inverse index missing %q: %s", family, jsonStr)
	}

	// Bob follows independently
	testing.SetRealm(testing.NewUserRealm(bob))
	Follow(cross(cur), family)
	uassert.Equal(t, 2, followerCount(family))

	// Bob unfollows — alice's follow stays
	Unfollow(cross(cur), family)
	uassert.Equal(t, 1, followerCount(family))

	// Unfollow when not following is a no-op (no panic)
	Unfollow(cross(cur), family)
	uassert.Equal(t, 1, followerCount(family))
}

func TestFollowValidation(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	resetRegistry(alice, alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsWithMessage(t, cur, "ariadne: invalid familyBase length", func() {
		Follow(cross(cur), "")
	})
	uassert.AbortsWithMessage(t, cur, "ariadne: familyBase must start with gno.land/", func() {
		Follow(cross(cur), "example.com/x")
	})
}

func TestFollowersPagination(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	resetRegistry(alice, alice)
	fam := "gno.land/p/nt/avl"

	for i := 0; i < 5; i++ {
		u := testutils.TestAddress("u" + string(rune('0'+i)))
		testing.SetRealm(testing.NewUserRealm(u))
		Follow(cross(cur), fam)
	}
	page := Followers(fam, 0, 2)
	if !strings.Contains(page, `"total":5`) {
		t.Errorf("total missing: %s", page)
	}
	if !strings.Contains(page, `"limit":2`) {
		t.Errorf("limit missing: %s", page)
	}
}

func TestRenderFollowing(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	resetRegistry(alice, alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	// Seed a family so the render shows block info
	indexerAddr = alice
	Upsert(cross(cur), "gno.land/p/nt/avl/v0", "package", "", alice.String(), 1)
	Upsert(cross(cur), "gno.land/p/nt/avl/v1", "package", "", alice.String(), 2)

	Follow(cross(cur), "gno.land/p/nt/avl")
	out := Render("following/" + alice.String())
	uassert.True(t, strings.Contains(out, "gno.land/p/nt/avl"), "family listed")
	uassert.True(t, strings.Contains(out, "v1"), "latest version shown")
	uassert.True(t, strings.Contains(out, "#2"), "latest block shown")
}
