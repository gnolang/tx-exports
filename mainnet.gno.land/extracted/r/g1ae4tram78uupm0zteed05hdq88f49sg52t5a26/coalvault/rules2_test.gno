package coalvault

import (
	"strings"
	"testing"

	"chain"
)

// Rule C (second review): the no-coins guard applies only when the call comes straight from a user.
func TestRuleCNoCoinsOnlyForUserCalls(cur realm, t *testing.T) {
	begin()
	defer end()
	as(carol)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5}})
	mustAbort(t, "takes no coins", func() { Sync(cross(cur)) })

	// a realm that calls in with coins is not refused by the guard (the body may still refuse for its own reason)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/middleman"))
	if r := revive(func() { Sync(cross(cur)) }); r != nil && strings.Contains(abortMsg(r), "takes no coins") {
		t.Fatal("a realm call with coins was refused by the no-coins guard")
	}
	testing.SetOriginSend(nil)
}
