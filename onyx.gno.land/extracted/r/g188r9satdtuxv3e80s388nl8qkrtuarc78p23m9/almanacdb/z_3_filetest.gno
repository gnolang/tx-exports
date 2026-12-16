// PKGPATH: gno.land/r/dev/almanac/main

package main

import (
	"chain"
	"testing"
	"time"

	"gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanacdb"
)

var (
	creator = address("g148esskg7wzxxw6axwv4j5nkgjzdp6v4zmy3pwc")
	keeperA = address("g17rgsdnfxzza0sdfsdma37sdwxagsz378833ca4")
)

func shaOf(c byte) string {
	s := ""
	for i := 0; i < 64; i++ {
		s += string(c)
	}
	return s
}

// A correction whose payload is identical to the original first print is
// rejected (it would add no claim). The abort ends the filetest, so this
// file's expected golden is the identical-to-original panic.
func main(cur realm) {
	almanacAddr := chain.PackageAddress("gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanacdb")

	ctx := testing.GetContext()
	ctx.Time = time.Unix(1796580000, 0)
	testing.SetContext(ctx)
	testing.SetHeight(310)

	obs := int64(1796576400)
	series := "z3-series"

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	testing.IssueCoins(almanacAddr, chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	almanacdb.Register(cross(cur), series, "Z3 Identical", "Test Source",
		"https://example.test/z3", "u", 0, 0, 1500, 3600, 86400)

	testing.SetRealm(testing.NewUserRealm(keeperA))
	testing.SetOriginSend(chain.Coins{})
	idA, _ := almanacdb.Submit(cross(cur), series, obs, 500, "ref-a", shaOf('a'), 0)
	println("first print:", idA)

	// Attempt a correction with the SAME value/ref/SHA as the original.
	println("attempting correction identical to original (expect abort)")
	almanacdb.Submit(cross(cur), series, obs, 500, "ref-a", shaOf('a'), idA)
}

// Output:
// first print: 1
// attempting correction identical to original (expect abort)

// Error:
// almanac: correction identical to the original
