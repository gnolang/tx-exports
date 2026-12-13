// After jarbug's Finish is refused, v0 stays frozen: the failed transaction
// changed nothing. Once the deadline passes anyone can thaw v0. jarbug is
// burned for good, and the admin announces the working jar/v1 instead.

// PKGPATH: gno.land/r/test/thaw
package thaw

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	jarv0 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
	jarv1 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v1"
	jarbug "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jarbug/v1"
)

const (
	v0path  = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
	v1path  = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v1"
	bugpath = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jarbug/v1"
)

var (
	admin = address("g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q")
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

type saving struct {
	who    address
	amount int64
	note   string
}

func main(cur realm) {
	refused := func(what string, fn func()) {
		r := revive(fn)
		if r == nil {
			panic(what + " was allowed")
		}
		println("refused:", what, "->", text(r))
	}

	for _, s := range []saving{
		{alice, 5_000_000, "saving for a new laptop"},
		{bob, 2_500_000, "bike"},
	} {
		coins := chain.Coins{{"ugnot", s.amount}}
		testing.SetRealm(testing.NewUserRealm(s.who))
		testing.SetOriginSend(coins)
		testing.IssueCoins(chain.PackageAddress(v0path), coins)
		jarv0.Deposit(cross(cur), s.note)
	}
	testing.SetOriginSend(nil)

	println("== jarbug copies everything, but its Finish is refused (see z1)")
	testing.SetRealm(testing.NewUserRealm(admin))
	jarv0.Announce(cross(cur), bugpath, "notes are limited to 16 bytes")
	jarbug.Ready(cross(cur))
	testing.SkipHeights(30)
	testing.SetRealm(testing.NewUserRealm(carol))
	println("pulled", jarbug.Pull(cross(cur), 100))
	println("v0:", jarv0.Status(), "| jarbug:", jarbug.Status())

	println("== v0 stays frozen until its deadline, then anyone can thaw it")
	testing.SkipHeights(120)
	refused("Thaw at the deadline", func() { jarv0.Thaw(cross(cur)) })
	testing.SkipHeights(1)
	println(jarv0.Render(""))
	jarv0.Thaw(cross(cur))
	println("v0:", jarv0.Status())
	println(jarv0.Render(""))
	testing.SetRealm(testing.NewUserRealm(alice))
	jarv0.Withdraw(cross(cur), 1_000_000)
	balances()

	println("== jarbug is burned; the working v1 takes over")
	testing.SetRealm(testing.NewUserRealm(admin))
	refused("Announce jarbug again", func() { jarv0.Announce(cross(cur), bugpath, "fixed, promise") })
	jarv0.Announce(cross(cur), v1path, "adds savings goals")
	jarv1.Ready(cross(cur))
	testing.SkipHeights(30)
	testing.SetRealm(testing.NewUserRealm(carol))
	refused("Pull by the burned jarbug", func() { jarbug.Pull(cross(cur), 100) })
	println("pulled", jarv1.Pull(cross(cur), 100))
	jarv1.Finish(cross(cur))
	println("v0:", jarv0.Status(), "| v1:", jarv1.Status())
	balances()
	println(jarv1.Render(""))
	println(jarbug.Render(""))
}

func balances() {
	rb := banker.NewReadonlyBanker()
	coins := func(a address) int64 { return rb.GetCoins(a).AmountOf("ugnot") }
	println("   ugnot held: v0", coins(chain.PackageAddress(v0path)), "v1", coins(chain.PackageAddress(v1path)),
		"jarbug", coins(chain.PackageAddress(bugpath)), "| alice's wallet", coins(alice))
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
// == jarbug copies everything, but its Finish is refused (see z1)
// pulled 2
// v0: frozen | jarbug: importing
// == v0 stays frozen until its deadline, then anyone can thaw it
// refused: Thaw at the deadline -> molt: migration deadline has not passed
// # Jar
//
// Put GNOT in a jar with a note and take it out whenever you like.
//
// > [!CAUTION]
// > **Moving to [gno.land/r/g1su6h…9e5q/jarbug/v1](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jarbug/v1): 2 of 2 jars copied.**
// > Changes are paused while the copy runs. Your coins stay here until the new version passes its checks. If it has not by block 273, anyone can call `Thaw` to reopen this realm.
//
// ## Jars
//
// | Owner | Saved | Note |
// | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 5 GNOT | saving for a new laptop |
// | g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu | 2.5 GNOT | bike |
//
// 2 jars hold 7.5 GNOT.
//
// ## Reopen
//
// The move missed its deadline. Anyone can reopen this realm:
//
// <gno-form exec="Thaw">
// </gno-form>
//
//
// v0: live
// # Jar
//
// Put GNOT in a jar with a note and take it out whenever you like.
//
// > [!NOTE]
// > **Stopped moves:** [gno.land/r/g1su6h…9e5q/jarbug/v1](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jarbug/v1). A realm whose move was stopped can never take over this one.
//
// ## Jars
//
// | Owner | Saved | Note |
// | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 5 GNOT | saving for a new laptop |
// | g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu | 2.5 GNOT | bike |
//
// 2 jars hold 7.5 GNOT.
//
// ## Use it
//
// Deposit sends GNOT with the call, so use your wallet or gnokey:
//
// ```
// gnokey maketx call \
//   -pkgpath gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0 \
//   -func Deposit -args "my note" -send 1000000ugnot \
//   -gas-fee 1000000ugnot -gas-wanted 20000000 -broadcast \
//   -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
//   YOURKEY
// ```
//
// <gno-form exec="Withdraw">
//   <gno-input name="amount" type="number" placeholder="ugnot" description="Take ugnot out of your jar (1 GNOT = 1000000 ugnot)" />
// </gno-form>
//
// <gno-form exec="SetNote">
//   <gno-input name="note" placeholder="What are you saving for?" />
// </gno-form>
//
//
//    ugnot held: v0 6500000 v1 0 jarbug 0 | alice's wallet 1000000
// == jarbug is burned; the working v1 takes over
// refused: Announce jarbug again -> molt: successor was thawed and cannot be announced again
// refused: Pull by the burned jarbug -> molt: caller is not the announced successor
// pulled 2
// v0: moved | v1: live
//    ugnot held: v0 0 v1 6500000 jarbug 0 | alice's wallet 1000000
// # Jar v1
//
// Put GNOT in a jar with a note, set a goal, and take it out whenever you like.
//
// > [!TIP]
// > **Moved from [gno.land/r/g1su6h…9e5q/jar/v0](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0) at block 304.** 2 jars and 6.5 GNOT came over. The count, the digest `d41a4e…c612` and the coins matched the old version, so this version opened.
//
// ## Jars
//
// | Owner | Saved | Goal | Note |
// | --- | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 4 GNOT | no goal | saving for a new laptop |
// | g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu | 2.5 GNOT | no goal | bike |
//
// 2 jars hold 6.5 GNOT.
//
// ## Use it
//
// Deposit sends GNOT with the call, so use your wallet or gnokey:
//
// ```
// gnokey maketx call \
//   -pkgpath gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v1 \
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
//
//
// # Jar v1 (broken)
//
// This successor cuts notes longer than 16 bytes while it imports them. Molt compares what it stored with what v0 sealed, so `Finish` fails and v0 keeps everything.
//
// > [!CAUTION]
// > **Stopped.** v0's deadline passed before this realm could finish, and [v0](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0) was thawed. This realm can never take over v0, and it never held any coins.
//
// ## What it stored
//
// | Owner | Note in v0 | Note as stored here |
// | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | saving for a new laptop | saving for a new |
// | g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu | bike | bike |
