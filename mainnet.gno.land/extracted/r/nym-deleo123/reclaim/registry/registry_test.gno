package registry

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-deleo123/reclaim/terms"
)

func noopReclaim(user address, max int) (int, int64) { return 0, 0 }
func noopQuery(user address) (int, int64)            { return 0, 0 }

func TestUsersCannotRegister(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	uassert.AbortsWithMessage(t, cur, "registry: only a realm can register itself", func() {
		Register(cross(cur), "x", "", terms.Fair(), noopReclaim, noopQuery)
	})
}

func TestRealmsCannotReclaimForUsers(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/sneaky"))
	uassert.AbortsWithMessage(t, cur, "registry: reclaiming must be signed by the user (MsgCall or MsgRun)", func() {
		ReclaimFrom(cross(cur), "gno.land/r/nym-deleo123/reclaim/demo/fairbook", 10)
	})
}

func TestUnknownRealm(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	uassert.AbortsWithMessage(t, cur, "registry: realm not registered: gno.land/r/nope", func() {
		ReclaimFrom(cross(cur), "gno.land/r/nope", 10)
	})
}

func TestRenderEmpty(cur realm, t *testing.T) {
	uassert.True(t, strings.Contains(Render(""), "Reclaim registry"))
	uassert.True(t, strings.Contains(Render("realm/gno.land/r/nope"), "Not registered"))
}
