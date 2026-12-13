// jarbug/v1 cuts notes longer than 16 bytes while it imports them. Molt
// compares what jarbug stored with what v0 sealed, so Finish panics. On chain
// the whole transaction is undone, Seal and its coin transfer included, and
// v0 keeps its jars and coins.

// PKGPATH: gno.land/r/test/badcopy
package badcopy

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	jarv0 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
	jarbug "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jarbug/v1"
)

const (
	v0path  = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
	bugpath = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jarbug/v1"
)

var (
	admin = address("g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q")
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

type saving struct {
	who    address
	amount int64
	note   string
}

func main(cur realm) {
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

	testing.SetRealm(testing.NewUserRealm(admin))
	jarv0.Announce(cross(cur), bugpath, "notes are limited to 16 bytes")
	jarbug.Ready(cross(cur))
	testing.SkipHeights(30)

	jarbug.Pull(cross(cur), 100) // alice's note is stored as "saving for a new"
	jarbug.Finish(cross(cur))
}

// Error:
// molt: digest mismatch: sealed 1cd76229718250b4304300d2a912a446bc2c4b63602f452e1597f9f9b12868d8, stored 6655ae36791e79231f5dd4be6509f86fb1100c17303b5582b485045a8cfdec5e
