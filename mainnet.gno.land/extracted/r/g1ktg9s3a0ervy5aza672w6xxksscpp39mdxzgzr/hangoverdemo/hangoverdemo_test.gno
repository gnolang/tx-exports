package hangoverdemo

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const self = "gno.land/r/g1ktg9s3a0ervy5aza672w6xxksscpp39mdxzgzr/hangoverdemo"

func TestTipAndWithdraw(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur))
	uassert.Equal(t, 5, Tip(cross(cur), 5))
	uassert.AbortsWithMessage(t, cur, self+": Tip: bad_amount: n must be 1..100, got 0", func() {
		Tip(cross(cur), 0)
	})

	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, self+": Withdraw: not_owner: "+bob.String()+" is not the owner", func() {
		Withdraw(cross(cur))
	})
	uassert.AbortsWithMessage(t, cur, self+": Claim: already_claimed: owned by "+alice.String(), func() {
		Claim(cross(cur))
	})

	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, 5, Withdraw(cross(cur)))
}
