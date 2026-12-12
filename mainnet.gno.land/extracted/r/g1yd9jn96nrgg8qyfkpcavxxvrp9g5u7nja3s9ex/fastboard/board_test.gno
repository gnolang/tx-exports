package fastboard

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	boss  = address("g1yd9jn96nrgg8qyfkpcavxxvrp9g5u7nja3s9ex")
)

func TestPostsLikesAndTopAuthor(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	a0 := AddPost(cross(cur), "hello")
	AddPost(cross(cur), "again")
	testing.SetRealm(testing.NewUserRealm(bob))
	b0 := AddPost(cross(cur), "hi")
	Like(cross(cur), a0)
	Like(cross(cur), a0)

	uassert.Equal(t, 3, Count())
	uassert.Equal(t, alice.String(), TopAuthor())
	uassert.True(t, strings.Contains(Render(""), "0. hello (2 likes)"))

	uassert.AbortsContains(t, cur, "not your post", func() { Delete(cross(cur), a0) })
	Delete(cross(cur), b0)
	uassert.Equal(t, 2, Count())
	uassert.AbortsContains(t, cur, "no such post", func() { Like(cross(cur), b0) })
}

func TestInputLimits(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "body is empty", func() { AddPost(cross(cur), "") })
	uassert.AbortsContains(t, cur, "longer than", func() { AddPost(cross(cur), strings.Repeat("x", MaxBodyLen+1)) })
}

func TestOwnerOnly(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "not owner", func() { SetTitle(cross(cur), "pwned") })

	testing.SetRealm(testing.NewUserRealm(boss))
	SetTitle(cross(cur), "Renamed")
	uassert.True(t, strings.HasPrefix(Render(""), "# Renamed"))
	TransferOwnership(cross(cur), alice)

	testing.SetRealm(testing.NewUserRealm(alice))
	SetTitle(cross(cur), "Alice's board")
}

func TestRenderIsPaginated(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	for i := 0; i < 45; i++ {
		AddPost(cross(cur), "p")
	}
	out := Render("")
	uassert.True(t, strings.Contains(out, "page 1/"), out)
	uassert.True(t, strings.Contains(Render("?page=2&size=20"), "page 2/"))
}
