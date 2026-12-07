package phaigodemo

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	"gno.land/r/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigo"
	token "gno.land/r/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigotoken"
)

const tokenKey = "gno.land/r/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigotoken.PHGT"

func TestSponsorAndReturn(cur realm, t *testing.T) {
	self := chain.PackageAddress("gno.land/r/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigodemo")
	sponsor := testutils.TestAddress("sponsor")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(sponsor))
	token.Faucet(cross(cur))
	start := token.BalanceOf(sponsor)
	token.Approve(cross(cur), self, 1_000)
	id := SponsorPacket(cross(cur), tokenKey, 1_000, 3, "thanks")

	// The packet belongs to this realm on Phaigo and is claimable by users.
	uassert.Equal(t, int64(1_000), phaigo.Liability(tokenKey))
	testing.SetRealm(testing.NewUserRealm(bob))
	share := phaigo.ClaimRedPacket(cross(cur), id, "")
	uassert.Equal(t, share, token.BalanceOf(bob))

	uassert.AbortsContains(t, cur, "not expired", func() { ReturnLeftover(cross(cur), id) })
	testing.SkipHeights(expiry/5 + 1)
	left := ReturnLeftover(cross(cur), id)
	uassert.Equal(t, int64(1_000)-share, left)
	uassert.Equal(t, start-share, token.BalanceOf(sponsor))
	uassert.Equal(t, int64(0), token.BalanceOf(self))
	uassert.Equal(t, int64(0), phaigo.Liability(tokenKey))
	uassert.AbortsContains(t, cur, "already returned", func() { ReturnLeftover(cross(cur), id) })

	uassert.NotEqual(t, "", Render(""))
}
