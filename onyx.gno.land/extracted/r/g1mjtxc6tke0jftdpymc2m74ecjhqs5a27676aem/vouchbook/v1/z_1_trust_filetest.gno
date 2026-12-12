// PKGPATH: gno.land/r/test/z_1_trust
package z_1_trust

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/vouchbook/v1"
)

const owner = address("g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem")

var (
	s1    = testutils.TestAddress("seed1")
	s2    = testutils.TestAddress("seed2")
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	bot1  = testutils.TestAddress("bot1")
	bot2  = testutils.TestAddress("bot2")
	bot3  = testutils.TestAddress("bot3")
)

func init(cur realm) {
	testing.SetRealm(testing.NewUserRealm(owner))
	vouchbook.AddSeed(cross(cur), s1)
	vouchbook.AddSeed(cross(cur), s2)

	// a ring of bots vouching for each other
	for _, p := range [][2]address{{bot1, bot2}, {bot1, bot3}, {bot2, bot1}, {bot2, bot3}, {bot3, bot1}, {bot3, bot2}} {
		testing.SetRealm(testing.NewUserRealm(p[0]))
		vouchbook.Vouch(cross(cur), p[1])
	}
	println("bot ring trusted:", vouchbook.IsTrusted(bot1), vouchbook.IsTrusted(bot2), vouchbook.IsTrusted(bot3))

	testing.SetRealm(testing.NewUserRealm(s1))
	vouchbook.Vouch(cross(cur), alice)
	println("alice after 1 vouch:", vouchbook.IsTrusted(alice))
	testing.SetRealm(testing.NewUserRealm(s2))
	vouchbook.Vouch(cross(cur), alice)
	println("alice after 2 vouches:", vouchbook.IsTrusted(alice), "hops", vouchbook.Hops(alice))

	testing.SetRealm(testing.NewUserRealm(alice))
	vouchbook.Vouch(cross(cur), bob)
	testing.SetRealm(testing.NewUserRealm(s1))
	vouchbook.Vouch(cross(cur), bob)
	println("bob:", vouchbook.IsTrusted(bob), "hops", vouchbook.Hops(bob))

	testing.SetRealm(testing.NewUserRealm(s2))
	vouchbook.Unvouch(cross(cur), alice)
	println("after unvouch alice/bob:", vouchbook.IsTrusted(alice), vouchbook.IsTrusted(bob))
}

func main() {
	println(len(vouchbook.Vouchers(bot3)), vouchbook.Hops(s1))
}

// Output:
// bot ring trusted: false false false
// alice after 1 vouch: false
// alice after 2 vouches: true hops 1
// bob: true hops 2
// after unvouch alice/bob: false false
// 2 0
