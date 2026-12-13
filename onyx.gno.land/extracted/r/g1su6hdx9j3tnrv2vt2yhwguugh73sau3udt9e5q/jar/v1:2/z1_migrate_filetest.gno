// Three people save in jar/v0. The admin announces jar/v1, which adds goals.
// After the notice period anyone runs the move: Pull until done, then Finish.
// The jars and the coins end up in v1, and v0 is closed for good.
//
// A deposit's coins are issued straight to v0, which is what -send does on
// chain before the call runs, so wallets only show what came back out.

// PKGPATH: gno.land/r/test/migrate
package migrate

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	jarv0 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
	jarv1 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v1"
)

const (
	v0path = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
	v1path = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v1"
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

	println("== three people save in v0")
	for _, s := range []saving{
		{alice, 5_000_000, "rent for march"},
		{bob, 2_500_000, "bike: new chain"},
		{carol, 1_000_000, ""},
	} {
		coins := chain.Coins{{"ugnot", s.amount}}
		testing.SetRealm(testing.NewUserRealm(s.who))
		testing.SetOriginSend(coins)
		testing.IssueCoins(chain.PackageAddress(v0path), coins)
		jarv0.Deposit(cross(cur), s.note)
	}
	testing.SetOriginSend(nil)
	balances()

	println("== the admin announces v1")
	testing.SetRealm(testing.NewUserRealm(alice))
	refused("Announce by a user", func() { jarv0.Announce(cross(cur), v1path, "adds savings goals") })
	testing.SetRealm(testing.NewUserRealm(admin))
	jarv0.Announce(cross(cur), v1path, "adds savings goals")
	println("v0:", jarv0.Status(), "| v1:", jarv1.Status())

	println("== v1 checks in from its own code; the notice period starts")
	testing.SetRealm(testing.NewUserRealm(carol))
	refused("Pull before v1 checks in", func() { jarv1.Pull(cross(cur), 10) })
	jarv1.Ready(cross(cur))

	println("== during the notice users can still leave, and nobody can copy")
	testing.SkipHeights(10)
	testing.SetRealm(testing.NewUserRealm(alice))
	jarv0.Withdraw(cross(cur), 500_000)
	refused("Pull before the notice ends", func() { jarv1.Pull(cross(cur), 10) })
	refused("Deposit into v1 before it opens", func() { jarv1.Deposit(cross(cur), "early") })
	balances()

	println("== after the notice anyone can run the move")
	testing.SkipHeights(20)
	testing.SetRealm(testing.NewUserRealm(carol))
	println("pulled", jarv1.Pull(cross(cur), 2))
	println("v0:", jarv0.Status(), "| v1:", jarv1.Status())
	testing.SetRealm(testing.NewUserRealm(bob))
	refused("Withdraw from v0 while frozen", func() { jarv0.Withdraw(cross(cur), 100_000) })
	refused("SetNote in v0 while frozen", func() { jarv0.SetNote(cross(cur), "changed") })
	refused("Finish before every record is copied", func() { jarv1.Finish(cross(cur)) })
	println("pulled", jarv1.Pull(cross(cur), 2))
	println("pulled", jarv1.Pull(cross(cur), 2))
	jarv1.Finish(cross(cur))
	println("v0:", jarv0.Status(), "| v1:", jarv1.Status())
	balances()

	println("== v0 is closed; v1 works and has goals")
	refused("Withdraw from v0 after the move", func() { jarv0.Withdraw(cross(cur), 100_000) })
	refused("Finish a second time", func() { jarv1.Finish(cross(cur)) })
	refused("Pull after the move", func() { jarv1.Pull(cross(cur), 10) })
	jarv1.Withdraw(cross(cur), 1_000_000)
	jarv1.SetGoal(cross(cur), 3_000_000)
	testing.SetRealm(testing.NewUserRealm(alice))
	jarv1.SetGoal(cross(cur), 4_000_000)
	balances()
	println(jarv1.Render(""))
}

func balances() {
	rb := banker.NewReadonlyBanker()
	coins := func(a address) int64 { return rb.GetCoins(a).AmountOf("ugnot") }
	println("   ugnot held: v0", coins(chain.PackageAddress(v0path)), "v1", coins(chain.PackageAddress(v1path)),
		"| wallets: alice", coins(alice), "bob", coins(bob), "carol", coins(carol))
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
// == three people save in v0
//    ugnot held: v0 8500000 v1 0 | wallets: alice 0 bob 0 carol 0
// == the admin announces v1
// refused: Announce by a user -> jar: admin only
// v0: announced | v1: pending
// == v1 checks in from its own code; the notice period starts
// refused: Pull before v1 checks in -> molt: successor has not checked in
// == during the notice users can still leave, and nobody can copy
// refused: Pull before the notice ends -> molt: notice period has not ended
// refused: Deposit into v1 before it opens -> molt: not open until the migration finishes
//    ugnot held: v0 8000000 v1 0 | wallets: alice 500000 bob 0 carol 0
// == after the notice anyone can run the move
// pulled 2
// v0: frozen | v1: importing
// refused: Withdraw from v0 while frozen -> molt: frozen while moving to the successor
// refused: SetNote in v0 while frozen -> molt: frozen while moving to the successor
// refused: Finish before every record is copied -> molt: records left to export
// pulled 1
// pulled 0
// v0: moved | v1: live
//    ugnot held: v0 0 v1 8000000 | wallets: alice 500000 bob 0 carol 0
// == v0 is closed; v1 works and has goals
// refused: Withdraw from v0 after the move -> molt: moved to the successor
// refused: Finish a second time -> molt: not allowed in this state
// refused: Pull after the move -> molt: not allowed in this state
//    ugnot held: v0 0 v1 7000000 | wallets: alice 500000 bob 1000000 carol 0
// # Jar v1
//
// Put GNOT in a jar with a note, set a goal, and take it out whenever you like.
//
// > [!TIP]
// > **Moved from [gno.land/r/g1su6h…9e5q/jar/v0](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0) at block 153.** 3 jars and 8 GNOT came over. The count, the digest `5262e6…ac05` and the coins matched the old version, so this version opened.
//
// ## Jars
//
// | Owner | Saved | Goal | Note |
// | --- | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 4.5 GNOT | ▓▓▓▓▓▓▓▓▓▓ 100% of 4 GNOT | rent for march |
// | g1vdshymmvta047h6lta047h6lta047h6l2asz94 | 1 GNOT | no goal |  |
// | g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu | 1.5 GNOT | ▓▓▓▓▓░░░░░ 50% of 3 GNOT | bike: new chain |
//
// 3 jars hold 7 GNOT.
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
