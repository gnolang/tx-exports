// PKGPATH: gno.land/r/test/stopped
package stopped

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	jarv0 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
	jarv1 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v1"
)

const v0path = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"

var admin = address("g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q")

// A user's note can't add a link to the page, and a v1 whose move was
// thawed says it is stopped instead of waiting for Finish.
func main(cur realm) {
	coins := chain.Coins{{"ugnot", 1_000_000}}
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	testing.SetOriginSend(coins)
	testing.IssueCoins(chain.PackageAddress(v0path), coins)
	jarv0.Deposit(cross(cur), `[claim](https://x) \[x](y) *bold*`)
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(admin))
	jarv0.Announce(cross(cur), "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v1", "adds savings goals")
	jarv1.Ready(cross(cur))
	testing.SkipHeights(30)
	println("pulled", jarv1.Pull(cross(cur), 1))
	testing.SkipHeights(121)
	jarv0.Thaw(cross(cur))
	println(jarv1.Render(""))
}

// Output:
// pulled 1
// # Jar v1
//
// Put GNOT in a jar with a note, set a goal, and take it out whenever you like.
//
// > [!CAUTION]
// > **Stopped.** v0's deadline passed before this version could finish, and v0 was thawed. This version can never take over v0. Any jars below are a partial copy with no coins behind them.
//
// ## Jars
//
// | Owner | Saved | Goal | Note |
// | --- | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 1 GNOT | no goal | \[claim\](https://x) \\\[x\](y) \*bold\* |
