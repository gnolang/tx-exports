package wall

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestUnlinkedCannotPost(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bot")))
	uassert.AbortsWithMessage(t, cur, "wall: link your X account with Callsign first", func() {
		Write(cross(cur), "gm")
	})
	uassert.Equal(t, 0, Count())
	uassert.True(t, strings.Contains(Render(""), "The wall is empty"))
}
