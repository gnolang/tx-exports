// PKGPATH: gno.land/r/demo/main

// Deposit as a direct user transaction is credited and fully backed.
package main

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"

	kinlock "gno.land/r/g1ysmk55202gxjkzxvgv8gzkdkm8a6axfzc4qe8x/kinlock/v1"
)

var (
	mom   = testutils.TestAddress("mom")
	pkg   = chain.PackageAddress("gno.land/r/g1ysmk55202gxjkzxvgv8gzkdkm8a6axfzc4qe8x/kinlock/v1")
	coins = chain.Coins{{"ugnot", 25_000_000}}
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(mom))
	id := kinlock.CreateCircle(cross(cur), "Fam", "mom", "demo")

	testing.IssueCoins(mom, coins)
	testing.SetOriginSend(coins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(mom, pkg, coins)
	kinlock.Deposit(cross(cur), id)
	println(kinlock.Audit())
}

// Output:
// tracked=25000000 sum=25000000 held=25000000 ok=true
