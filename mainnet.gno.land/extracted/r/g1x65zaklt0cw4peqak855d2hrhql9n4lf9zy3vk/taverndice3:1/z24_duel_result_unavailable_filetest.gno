// PKGPATH: gno.land/r/test
package test

import (
	"strings"

	"chain"
	"testing"

	"gno.land/r/g1x65zaklt0cw4peqak855d2hrhql9n4lf9zy3vk/taverndice3"
)

func main(cur realm) {
	challenger := chain.PackageAddress("gno.land/r/test/challenger")

	testing.SetRealm(testing.NewUserRealm(challenger))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	id := taverndice3.OpenDuel(cross(cur), 1000, taverndice3.CommitOf("alpha-secret"))

	// An open duel is pending: no dice, no winner, no secrets, and
	// no opponent commitment yet (commito "-").
	fields := strings.Fields(taverndice3.DuelResult(id))
	println(fields[2] + " " + fields[3]) // result pending
	println(fields[5])                   // dicec value
	println(fields[13])                  // winner value
	println(fields[21])                  // commito value
}

// Output:
// result pending
// -
// -
// -
