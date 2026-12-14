// The same jars move twice: v0 to v1, then v1 to v2. v1 holds a Sink and a
// Source, and cannot announce its own move until its Sink has opened, or the
// coins still on their way in from v0 would be stranded.

// PKGPATH: gno.land/r/test/twohops
package twohops

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	jarv0 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
	jarv1 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v1"
	jarv2 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v2"
)

const (
	v0path = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
	v1path = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v1"
	v2path = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v2"
)

var (
	admin = address("g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q")
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

func main(cur realm) {
	refused := func(what string, fn func()) {
		r := revive(fn)
		if r == nil {
			panic(what + " was allowed")
		}
		println("refused:", what, "->", text(r))
	}

	for _, who := range []address{alice, bob} {
		coins := chain.Coins{{"ugnot", 2_000_000}}
		testing.SetRealm(testing.NewUserRealm(who))
		testing.SetOriginSend(coins)
		testing.IssueCoins(chain.PackageAddress(v0path), coins)
		jarv0.Deposit(cross(cur), "first jar")
	}
	testing.SetOriginSend(nil)

	println("== v1 may not move on while it is still moving in")
	testing.SetRealm(testing.NewUserRealm(admin))
	jarv0.Announce(cross(cur), v1path, "adds savings goals")
	refused("v1 announces v2 before it opens", func() { jarv1.Announce(cross(cur), v2path, "too early") })
	jarv1.Ready(cross(cur))
	testing.SkipHeights(30)
	jarv1.Pull(cross(cur), 100)
	refused("v1 announces v2 halfway through", func() { jarv1.Announce(cross(cur), v2path, "too early") })
	jarv1.Finish(cross(cur))
	println("v0:", jarv0.Status(), "| v1:", jarv1.Status(), "| v2:", jarv2.Status())

	println("== people use v1, then v1 moves to v2 the same way")
	testing.SetRealm(testing.NewUserRealm(alice))
	jarv1.SetGoal(cross(cur), 5_000_000)
	testing.SetRealm(testing.NewUserRealm(admin))
	jarv1.Announce(cross(cur), v2path, "shows when each jar last changed")
	testing.SetRealm(testing.NewUserRealm(bob))
	jarv2.Ready(cross(cur))
	jarv1.Withdraw(cross(cur), 500_000) // still allowed during the notice
	testing.SkipHeights(30)
	jarv2.Pull(cross(cur), 100)
	jarv2.Finish(cross(cur))
	println("v0:", jarv0.Status(), "| v1:", jarv1.Status(), "| v2:", jarv2.Status())

	rb := banker.NewReadonlyBanker()
	for _, p := range []string{v0path, v1path, v2path} {
		println("   ugnot held by", p[len(p)-2:], rb.GetCoins(chain.PackageAddress(p)).AmountOf("ugnot"))
	}
	refused("Withdraw from v1 after its move", func() { jarv1.Withdraw(cross(cur), 1) })
	jarv2.Withdraw(cross(cur), 500_000)
	println(jarv2.Render(""))
}

func text(r any) string {
	switch v := r.(type) {
	case error:
		return v.Error()
	case string:
		return v
	}
	return "unknown panic"
}

// Output:
// == v1 may not move on while it is still moving in
// refused: v1 announces v2 before it opens -> molt: not open until the migration finishes
// refused: v1 announces v2 halfway through -> molt: not open until the migration finishes
// v0: moved | v1: live | v2: pending
// == people use v1, then v1 moves to v2 the same way
// v0: moved | v1: moved | v2: live
//    ugnot held by v0 0
//    ugnot held by v1 0
//    ugnot held by v2 3500000
// refused: Withdraw from v1 after its move -> molt: moved to the successor
// # Jar v2
//
// Put GNOT in a jar with a note, set a goal, and take it out whenever you like. New in v2: each jar shows the block of its last change.
//
// > [!TIP]
// > **Moved from [gno.land/r/g1su6h…9e5q/jar/v1](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v1) at block 183.** 2 jars and 3.5 GNOT came over. The count, the digest `566226…f473` and the coins matched the old version, so this version opened.
//
// ## Jars
//
// | Owner | Saved | Goal | Last change | Note |
// | --- | --- | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 2 GNOT | ▓▓▓▓░░░░░░ 40% of 5 GNOT | 183 | first jar |
// | g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu | 1 GNOT | no goal | 183 | first jar |
//
// 2 jars hold 3 GNOT.
//
// ## Use it
//
// Deposit sends GNOT with the call, so use your wallet or gnokey:
//
// ```
// gnokey maketx call \
//   -pkgpath gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v2 \
//   -func Deposit -args "my note" -send 1000000ugnot \
//   -gas-fee 1000000ugnot -gas-wanted 20000000 -broadcast \
//   -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
//   YOURKEY
// ```
//
// <gno-form exec="SetGoal">
//   <gno-input name="goal" type="number" placeholder="ugnot" description="What you are saving towards, in ugnot (1 GNOT = 1000000 ugnot)" />
// </gno-form>
//
// <gno-form exec="Withdraw">
//   <gno-input name="amount" type="number" placeholder="ugnot" description="Take ugnot out of your jar (1 GNOT = 1000000 ugnot)" />
// </gno-form>
//
// <gno-form exec="SetNote">
//   <gno-input name="note" placeholder="What are you saving for?" />
// </gno-form>
