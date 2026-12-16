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

// Correction cap: three distinct corrections are accepted; a fourth
// distinct correction aborts. The abort ends the filetest, so this file's
// expected golden is the cap panic.
func main(cur realm) {
	almanacAddr := chain.PackageAddress("gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanacdb")

	ctx := testing.GetContext()
	ctx.Time = time.Unix(1796580000, 0)
	testing.SetContext(ctx)
	testing.SetHeight(300)

	obs := int64(1796576400)
	series := "z2-series"

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	testing.IssueCoins(almanacAddr, chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	almanacdb.Register(cross(cur), series, "Z2 Cap", "Test Source",
		"https://example.test/z2", "u", 0, 0, 1500, 3600, 86400)

	testing.SetRealm(testing.NewUserRealm(keeperA))
	testing.SetOriginSend(chain.Coins{})
	idA, _ := almanacdb.Submit(cross(cur), series, obs, 500, "ref-a", shaOf('a'), 0)
	println("first print:", idA)

	testing.SetRealm(testing.NewUserRealm(keeperB))
	testing.SetOriginSend(chain.Coins{})
	idC1, _ := almanacdb.Submit(cross(cur), series, obs, 501, "ref-c1", shaOf('b'), idA)
	println("correction 1:", idC1)
	idC2, _ := almanacdb.Submit(cross(cur), series, obs, 502, "ref-c2", shaOf('c'), idA)
	println("correction 2:", idC2)
	idC3, _ := almanacdb.Submit(cross(cur), series, obs, 503, "ref-c3", shaOf('d'), idA)
	println("correction 3:", idC3)

	// Fourth distinct correction: the cap must abort.
	println("attempting 4th distinct correction (expect abort)")
	almanacdb.Submit(cross(cur), series, obs, 504, "ref-c4", shaOf('e'), idA)
}

// Output:
// first print: 1
// correction 1: 2
// correction 2: 3
// correction 3: 4
// attempting 4th distinct correction (expect abort)

// Error:
// almanac: correction cap reached (max 3 distinct corrections)
