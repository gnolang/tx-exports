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
	keeperB = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
)

func shaOf(c byte) string {
	s := ""
	for i := 0; i < 64; i++ {
		s += string(c)
	}
	return s
}

// A correction-of-a-correction is rejected: corrects must reference the
// first print's reading ID, and the O index only ever holds original IDs.
// The abort ends the filetest, so this file's expected golden is the
// wrong-corrects-ID panic.
func main(cur realm) {
	almanacAddr := chain.PackageAddress("gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanacdb")

	ctx := testing.GetContext()
	ctx.Time = time.Unix(1796580000, 0)
	testing.SetContext(ctx)
	testing.SetHeight(320)

	obs := int64(1796576400)
	series := "z4-series"

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	testing.IssueCoins(almanacAddr, chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	almanacdb.Register(cross(cur), series, "Z4 Wrong Corrects", "Test Source",
		"https://example.test/z4", "u", 0, 0, 1500, 3600, 86400)

	testing.SetRealm(testing.NewUserRealm(keeperA))
	testing.SetOriginSend(chain.Coins{})
	idA, _ := almanacdb.Submit(cross(cur), series, obs, 500, "ref-a", shaOf('a'), 0)
	println("first print:", idA)

	testing.SetRealm(testing.NewUserRealm(keeperB))
	testing.SetOriginSend(chain.Coins{})
	idC1, _ := almanacdb.Submit(cross(cur), series, obs, 501, "ref-c1", shaOf('b'), idA)
	println("correction 1:", idC1)

	// Attempt to correct the CORRECTION (corrects = idC1, not the original).
	println("attempting correction-of-a-correction (expect abort)")
	almanacdb.Submit(cross(cur), series, obs, 502, "ref-c2", shaOf('c'), idC1)
}

// Output:
// first print: 1
// correction 1: 2
// attempting correction-of-a-correction (expect abort)

// Error:
// almanac: corrects must equal the first print's reading ID
