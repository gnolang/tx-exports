package unfairbook

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// In unfairbook, a moderator CAN delete Alice's post. On chain, the moderator
// signs that transaction and therefore receives Alice's deposit refund.
// (The refund itself is proven in realms/testdata/reclaim_refunds.txtar.)
func TestModeratorDeletesOthersPost(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	mod := testutils.TestAddress("moderator")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := AddPost(cross(cur), "alice paid for these bytes")
	uassert.Equal(t, 1, Count())

	testing.SetRealm(testing.NewUserRealm(mod))
	uassert.AbortsWithMessage(t, cur, "unfairbook: not a moderator", func() {
		ModeratorDelete(cross(cur), id)
	})
	BecomeModerator(cross(cur))
	ModeratorDelete(cross(cur), id)
	uassert.Equal(t, 0, Count())
}
