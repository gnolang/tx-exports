// PKGPATH: gno.land/r/test/z_1_vote
package z_1_vote

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/humanpoll/v1"
	"gno.land/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/vouchbook/v1"
)

func init(cur realm) {
	s1, s2, alice := testutils.TestAddress("seed1"), testutils.TestAddress("seed2"), testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(address("g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem")))
	vouchbook.AddSeed(cross(cur), s1)
	vouchbook.AddSeed(cross(cur), s2)
	testing.SetRealm(testing.NewUserRealm(s1))
	vouchbook.Vouch(cross(cur), alice)
	humanpoll.Vote(cross(cur), true)
	testing.SetRealm(testing.NewUserRealm(s2))
	vouchbook.Vouch(cross(cur), alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	humanpoll.Vote(cross(cur), false)
}

func main() {
	println(humanpoll.Render(""))
}

// Output:
// # <gno-icon name="chart-bar" /> Human poll
//
// ## Should Gno.land apps check for real humans before airdrops?
//
// One human, one vote. Bots can call this realm all day; their votes bounce. Only addresses trusted in [Vouchbook](/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/vouchbook/v1) count.
//
// <gno-columns>
// <gno-frame>
//
// ### Yes: 1
//
// `██████████░░░░░░░░░░` 50%
//
// </gno-frame>
// <gno-columns-sep>
// <gno-frame>
//
// ### No: 1
//
// `██████████░░░░░░░░░░` 50%
//
// </gno-frame>
// </gno-columns>
//
// **2** verified human vote(s) so far.
//
// ## <gno-icon name="check-circle" /> Cast your vote
//
// <gno-form exec="Vote">
//   <gno-input name="agree" type="radio" value="true" placeholder="Yes" />
//   <gno-input name="agree" type="radio" value="false" placeholder="No" />
// </gno-form>
//
// > [!INFO] Not trusted yet?
// > Ask 2 trusted people to vouch for you in [Vouchbook](/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/vouchbook/v1). It takes one transaction each.
//
// <gno-button href="/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/vouchbook/v1" label="Open Vouchbook" variant="outline" />
