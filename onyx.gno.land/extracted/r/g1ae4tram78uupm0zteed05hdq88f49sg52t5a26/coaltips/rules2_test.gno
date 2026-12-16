package coaltips

import (
	"strings"
	"testing"
)

// Rule C (second review): the no-coins guard applies only when the call comes straight from a user.
func TestRuleCWithdrawNoCoinsOnlyForUserCalls(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	testing.SetOriginSend(chainCoins("ugnot", 5))
	mustAbort(t, "takes no coins", func() { Withdraw(cross(cur), relayer, relayer, 1, 0, nil) })

	// a realm that calls in with coins passes the guard and fails on its own check (invalid destination)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/middleman"))
	if r := revive(func() { Withdraw(cross(cur), relayer, address(""), 1, 0, nil) }); r == nil || strings.Contains(abortMsg(r), "takes no coins") {
		t.Fatal("a realm call with coins must pass the guard")
	}
	testing.SetOriginSend(nil)
}
