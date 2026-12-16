// PKGPATH: gno.land/r/dev/almanac/main

package main

import (
	"chain"
	"chain/banker"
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

// Funding and settlement math: Register seeds the series, a keeper first
// print is reimbursed, Credit tops it up, and a market realm settles a read
// with the fixed fee. The banker-anchored invariant Paid - Claimed ==
// balance must hold at every controlled step.
func main(cur realm) {
	almanacAddr := chain.PackageAddress("gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanacdb")
	rb := banker.NewReadonlyBanker()

	ctx := testing.GetContext()
	ctx.Time = time.Unix(1796580000, 0)
	testing.SetContext(ctx)
	testing.SetHeight(330)

	obs := int64(1796576400)
	series := "z5-series"

	// Register with the 5,000,000 ugnot minimum deposit.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	testing.IssueCoins(almanacAddr, chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	almanacdb.Register(cross(cur), series, "Z5 Funding", "Test Source",
		"https://example.test/z5", "u", 0, 0, 1500, 3600, 86400)

	dep, paid, claimed, avail, _ := almanacdb.Fund(series)
	println("after register: dep paid claimed avail:", dep, paid, claimed, avail)
	println("invariant after register:", paid-claimed == rb.GetCoin(almanacAddr, "ugnot"))

	// Keeper first print -> reimbursement 100,000 ugnot.
	testing.SetRealm(testing.NewUserRealm(keeperA))
	testing.SetOriginSend(chain.Coins{})
	idA, _ := almanacdb.Submit(cross(cur), series, obs, 500, "ref-a", shaOf('a'), 0)
	println("first print:", idA)
	dep, paid, claimed, avail, _ = almanacdb.Fund(series)
	println("after insert: dep paid claimed avail:", dep, paid, claimed, avail)
	println("invariant after insert:", paid-claimed == rb.GetCoin(almanacAddr, "ugnot"))
	println("keeperA reimbursed:", rb.GetCoin(keeperA, "ugnot") == 100000)

	// Credit top-up of 500,000 ugnot (permissionless direct payer).
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500000}})
	testing.IssueCoins(almanacAddr, chain.Coins{{Denom: "ugnot", Amount: 500000}})
	almanacdb.Credit(cross(cur), series)
	dep, paid, claimed, avail, _ = almanacdb.Fund(series)
	println("after credit: dep paid claimed avail:", dep, paid, claimed, avail)
	println("invariant after credit:", paid-claimed == rb.GetCoin(almanacAddr, "ugnot"))

	// Market realm escrow sends the 20,000 ugnot fee to Almanac's native
	// address (simulated by crediting the realm balance), then settles.
	testing.IssueCoins(almanacAddr, chain.Coins{{Denom: "ugnot", Amount: 20000}})
	println("unallocated fee present:", rb.GetCoin(almanacAddr, "ugnot")-(paid-claimed) == 20000)

	// SettleRead requires a package realm caller.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/dev/z5market"))
	sv, sa, sr := almanacdb.SettleRead(cross(cur), series, obs)
	println("settle returns:", sv, sa, sr)

	gv, ga, gr, gok := almanacdb.GetCanonical(series, obs)
	println("settle matches canonical:", sv == gv && sa == ga && sr == gr && gok)

	dep, paid, claimed, avail, _ = almanacdb.Fund(series)
	println("after settle: dep paid claimed avail:", dep, paid, claimed, avail)
	println("invariant after settle:", paid-claimed == rb.GetCoin(almanacAddr, "ugnot"))
	println("fee credited to Paid (paid==5520000):", paid == 5520000)
}

// Output:
// after register: dep paid claimed avail: 5000000 5000000 0 5000000
// invariant after register: true
// first print: 1
// after insert: dep paid claimed avail: 5000000 5000000 100000 4900000
// invariant after insert: true
// keeperA reimbursed: true
// after credit: dep paid claimed avail: 5000000 5500000 100000 5400000
// invariant after credit: true
// unallocated fee present: true
// settle returns: 500 330 1
// settle matches canonical: true
// after settle: dep paid claimed avail: 5000000 5520000 100000 5420000
// invariant after settle: true
// fee credited to Paid (paid==5520000): true
