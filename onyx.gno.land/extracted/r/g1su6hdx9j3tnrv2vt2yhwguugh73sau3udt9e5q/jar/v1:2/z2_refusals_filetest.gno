// Calls that must never work, whoever makes them: exporting or sealing from
// anything but the announced successor, announcing a bad successor, and
// moving out of order. Each one panics and, on chain, undoes its transaction.

// PKGPATH: gno.land/r/test/refusals
package refusals

import (
	"chain"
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
	admin   = address("g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q")
	alice   = testutils.TestAddress("alice")
	mallory = testutils.TestAddress("mallory")
)

func main(cur realm) {
	refused := func(what string, fn func()) {
		r := revive(fn)
		if r == nil {
			panic(what + " was allowed")
		}
		println("refused:", what, "->", text(r))
	}

	println("== a deposit must come straight from a wallet")
	coins := chain.Coins{{"ugnot", 3_000_000}}
	testing.SetOriginSend(coins)
	// A realm in the middle could keep the coins and still forward the
	// call, so OriginSend would not prove that the jar was paid.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/middleman"))
	refused("Deposit through another realm", func() { jarv0.Deposit(cross(cur), "relayed") })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(v0path), coins)
	jarv0.Deposit(cross(cur), "keep me safe")
	testing.SetOriginSend(nil)
	println("alice's direct deposit went through")

	println("== before any announcement")
	testing.SetRealm(testing.NewUserRealm(mallory))
	refused("Export by a user", func() { jarv0.Export(cross(cur), 10) })
	refused("Seal by a user", func() { jarv0.Seal(cross(cur)) })
	refused("Thaw when nothing is frozen", func() { jarv0.Thaw(cross(cur)) })
	refused("Cancel by a user", func() { jarv0.Cancel(cross(cur)) })

	println("== bad announcements")
	testing.SetRealm(testing.NewUserRealm(admin))
	refused("Announce a pure package", func() { jarv0.Announce(cross(cur), "gno.land/p/demo/x", "") })
	refused("Announce itself", func() { jarv0.Announce(cross(cur), v0path, "") })
	refused("Announce a path with markup in it", func() { jarv0.Announce(cross(cur), "gno.land/r/x](http://evil.example)", "") })
	refused("Announce with a note over 280 bytes", func() { jarv0.Announce(cross(cur), v1path, string(make([]byte, 281))) })
	jarv0.Announce(cross(cur), v1path, "adds savings goals")
	refused("Announce twice", func() { jarv0.Announce(cross(cur), v1path, "") })

	println("== until v1 checks in, the notice period does not start")
	testing.SkipHeights(500)
	testing.SetRealm(testing.NewUserRealm(mallory))
	refused("Pull before v1 checks in, 500 blocks later", func() { jarv1.Pull(cross(cur), 10) })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/mallory"))
	refused("CheckIn by another realm", func() { jarv0.CheckIn(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	jarv1.Ready(cross(cur))
	refused("Ready twice", func() { jarv1.Ready(cross(cur)) })
	refused("Pull right after the check-in", func() { jarv1.Pull(cross(cur), 10) })

	println("== after the notice, only v1 may export or seal")
	testing.SkipHeights(30)
	testing.SetRealm(testing.NewUserRealm(mallory))
	refused("Export by a user", func() { jarv0.Export(cross(cur), 10) })
	refused("Seal by a user", func() { jarv0.Seal(cross(cur)) })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/mallory"))
	refused("Export by another realm", func() { jarv0.Export(cross(cur), 10) })
	refused("Seal by another realm", func() { jarv0.Seal(cross(cur)) })
	println("v0:", jarv0.Status(), "(nothing was copied)")

	println("== the admin can still call it off before the copy starts")
	testing.SetRealm(testing.NewUserRealm(admin))
	jarv0.Cancel(cross(cur))
	println("v0:", jarv0.Status())
	testing.SetRealm(testing.NewUserRealm(alice))
	refused("Pull after the cancel", func() { jarv1.Pull(cross(cur), 10) })
	jarv0.SetNote(cross(cur), "still here")
	println("v0 works again: alice changed her note")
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
// == a deposit must come straight from a wallet
// refused: Deposit through another realm -> jar: call Deposit directly from your wallet
// alice's direct deposit went through
// == before any announcement
// refused: Export by a user -> molt: not allowed in this state
// refused: Seal by a user -> molt: not allowed in this state
// refused: Thaw when nothing is frozen -> molt: not allowed in this state
// refused: Cancel by a user -> jar: admin only
// == bad announcements
// refused: Announce a pure package -> molt: bad successor path
// refused: Announce itself -> molt: bad successor path
// refused: Announce a path with markup in it -> molt: bad successor path
// refused: Announce with a note over 280 bytes -> molt: note too long
// refused: Announce twice -> molt: not allowed in this state
// == until v1 checks in, the notice period does not start
// refused: Pull before v1 checks in, 500 blocks later -> molt: successor has not checked in
// refused: CheckIn by another realm -> molt: caller is not the announced successor
// refused: Ready twice -> molt: not allowed in this state
// refused: Pull right after the check-in -> molt: notice period has not ended
// == after the notice, only v1 may export or seal
// refused: Export by a user -> molt: caller is not the announced successor
// refused: Seal by a user -> molt: caller is not the announced successor
// refused: Export by another realm -> molt: caller is not the announced successor
// refused: Seal by another realm -> molt: caller is not the announced successor
// v0: announced (nothing was copied)
// == the admin can still call it off before the copy starts
// v0: live
// refused: Pull after the cancel -> molt: not allowed in this state
// v0 works again: alice changed her note
