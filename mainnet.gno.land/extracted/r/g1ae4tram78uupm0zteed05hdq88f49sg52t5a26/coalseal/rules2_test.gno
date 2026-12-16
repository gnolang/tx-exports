package coalseal

import (
	"chain"
	"testing"
)

// Rule C (second review): the no-coins guard applies only when the call comes straight from a user.
// A realm that calls in (for example a fee-charging front end that forwards its coins) is not refused.
func TestRuleCRealmCallMayCarryCoins(cur realm, t *testing.T) {
	begin()
	defer end()
	testing.SetOriginSend(chain.Coins{{"ugnot", 5}})
	defer testing.SetOriginSend(nil)

	// a user calls directly with coins: refused
	as(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "takes no coins", func() { Commit(cross(cur), fill32(0x12)) })

	// a realm calls in with the same coins: the call goes through
	testing.SetRealm(testing.NewCodeRealm(consumer))
	Commit(cross(cur), fill32(0x13))
}
