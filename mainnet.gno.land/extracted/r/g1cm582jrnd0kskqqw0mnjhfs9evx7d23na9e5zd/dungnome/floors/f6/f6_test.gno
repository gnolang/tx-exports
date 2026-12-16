package f6

import (
	"strings"
	"testing"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestRejectsNonToken(cur realm, t *testing.T) {
	uassert.Equal(t, "solution must be your *grc20.Token", trial{}.Run(cross(cur), "g1hero", "not a token"))
}

// A token made here belongs to the pack realm (cur is the pack), so for hero
// g1hero it is someone else's token. The full player flow, with a token made
// by the player's own realm, is covered by the core filetests.
func TestRejectsSomeoneElsesToken(cur realm, t *testing.T) {
	tok, _ := grc20.NewToken("Other Gold", "GNOME", 0, 0, cur)
	msg := trial{}.Run(cross(cur), "g1hero", tok)
	uassert.True(t, strings.HasPrefix(msg, "the token must be created by your own realm"))
}
