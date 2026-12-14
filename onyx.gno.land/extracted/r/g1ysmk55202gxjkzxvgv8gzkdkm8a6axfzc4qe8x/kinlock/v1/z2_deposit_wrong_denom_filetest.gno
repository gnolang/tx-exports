// PKGPATH: gno.land/r/demo/main

// Deposits in any denom other than ugnot are rejected.
package main

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"

	kinlock "gno.land/r/g1ysmk55202gxjkzxvgv8gzkdkm8a6axfzc4qe8x/kinlock/v1"
)

func main(cur realm) {
	mom := testutils.TestAddress("mom")
	testing.SetRealm(testing.NewUserRealm(mom))
	id := kinlock.CreateCircle(cross(cur), "Fam", "mom", "demo")
	testing.SetOriginSend(chain.Coins{{"foo", 1}})
	kinlock.Deposit(cross(cur), id)
}

// Error:
// send ugnot only
