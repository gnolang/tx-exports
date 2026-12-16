package fairbook

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-deleo123/reclaim/owned"
	"gno.land/r/nym-deleo123/reclaim/registry"
)

const selfPath = "gno.land/r/nym-deleo123/reclaim/demo/fairbook"

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	mod   = testutils.TestAddress("moderator")
)

func TestModeratorCanOnlyHide(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := AddPost(cross(cur), "hello from alice")

	testing.SetRealm(testing.NewUserRealm(mod))
	BecomeModerator(cross(cur))
	Hide(cross(cur), id, "spam")
	uassert.Equal(t, 1, board.Store().Size()) // hidden, bytes kept

	// the moderator cannot free alice's bytes (and so cannot collect her refund)
	uassert.AbortsWithMessage(t, cur, owned.ErrNotOwner, func() {
		Release(cross(cur), id)
	})

	// alice releases her own post: she signs, she gets the refund
	testing.SetRealm(testing.NewUserRealm(alice))
	Release(cross(cur), id)
	uassert.Equal(t, 0, board.Store().Size())
}

func TestNonModeratorCannotHide(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := AddPost(cross(cur), "another post")
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "fairbook: not a moderator", func() {
		Hide(cross(cur), id, "nope")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	Release(cross(cur), id)
}

// The registry calls this realm's reclaim handler inside the user's own
// transaction: the bytes freed are the user's own records.
func TestReclaimThroughRegistry(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	RegisterWithReclaim(cross(cur))
	uassert.True(t, registry.IsRegistered(selfPath))

	testing.SetRealm(testing.NewUserRealm(alice))
	AddPost(cross(cur), "one")
	AddPost(cross(cur), "two")
	testing.SetRealm(testing.NewUserRealm(bob))
	AddPost(cross(cur), "bob keeps this")

	n, bytes := registry.Reclaimable(alice, selfPath)
	uassert.Equal(t, 2, n)
	uassert.True(t, bytes > 0)

	testing.SetRealm(testing.NewUserRealm(alice))
	got, _ := registry.ReclaimFrom(cross(cur), selfPath, 10)
	uassert.Equal(t, 2, got)
	n, _ = registry.Reclaimable(alice, selfPath)
	uassert.Equal(t, 0, n)
	// bob's post is untouched
	n, _ = registry.Reclaimable(bob, selfPath)
	uassert.Equal(t, 1, n)
}

func TestRender(cur realm, t *testing.T) {
	out := Render("")
	uassert.True(t, len(out) > 0)
}
