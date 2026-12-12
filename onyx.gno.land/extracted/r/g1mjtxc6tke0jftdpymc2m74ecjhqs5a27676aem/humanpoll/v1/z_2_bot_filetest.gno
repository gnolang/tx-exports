// PKGPATH: gno.land/r/test/z_2_bot
package z_2_bot

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/humanpoll/v1"
)

func init(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bot")))
	humanpoll.Vote(cross(cur), true)
}

func main() {}

// Error:
// not trusted yet: ask 2 trusted people to vouch for you in vouchbook
