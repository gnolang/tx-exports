// PKGPATH: gno.land/r/dev/almanac/main

package main

import (
	"chain"
	"chain/banker"
	"testing"
	"time"

	"gno.land/p/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanactypes"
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

// P1-1 surplus lock: reimbursement may only draw against the amounts
// allocated to the series (Paid - Claimed). Unallocated surplus from
// unsolicited sends stays locked until a Credit allocates it: with the
// reserves below the stipend but a surplus present, Submit must return
// Unfunded and write nothing; after crediting, the same series pays the
// keeper from its allocated reserves.
func main(cur realm) {
	almanacAddr := chain.PackageAddress("gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanacdb")
	rb := banker.NewReadonlyBanker()

	ctx := testing.GetContext()
	ctx.Time = time.Unix(1796580000, 0)
testing.SetContext(ctx)
	testing.SetHeight(660)

	series := "z6-series"
	base := int64(1796580000)

	// Register with the 5,000,000 ugnot minimum deposit. Period 0 (native
	// observation timestamps) lets the drain below use many distinct
	// observations inside the maximum-age window.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	testing.IssueCoins(almanacAddr, chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	almanacdb.Register(cross(cur), series, "Z6 Surplus Lock", "Test Source",
		"https://example.test/z6", "u", 0, 0, 1500, 0, 86400)

	// Drain the fund: 50 paid originals reduce the reserves
	// 5,000,000 -> 0 (each insertion pays the 100,000 stipend to the
	// inserting keeper).
	testing.SetRealm(testing.NewUserRealm(keeperA))
	testing.SetOriginSend(chain.Coins{})
	for i := 0; i < 50; i++ {
		almanacdb.Submit(cross(cur), series, base-int64(i), 100, "drain", shaOf('a'), 0)
	}

	dep, paid, claimed, avail, ok := almanacdb.Fund(series)
	println("drained fund: dep paid claimed avail ok:", dep, paid, claimed, avail, ok)
	println("reserves zero:", paid-claimed == 0)
	println("realm balance zero:", rb.GetCoin(almanacAddr, "ugnot") == 0)
	println("keeperA reimbursed exactly 50x:", rb.GetCoin(keeperA, "ugnot") == 5000000)

	// Unsolicited surplus: 500,000 ugnot sent straight to the realm with
	// no Credit. It is unallocated and must stay locked for reimbursement.
	testing.IssueCoins(almanacAddr, chain.Coins{{Denom: "ugnot", Amount: 500000}})
	println("surplus is the whole realm balance:", rb.GetCoin(almanacAddr, "ugnot") == 500000)
	dep, paid, claimed, avail, _ = almanacdb.Fund(series)
	println("surplus shows as available, still unallocated:", avail == 500000 && paid == 5000000 && claimed == 5000000)

	// P1-1 core: keeper B cannot claim the unallocated surplus. Ordinary
	// Submit refuses: no write, no reimbursement.
	obsB := base - 50
	testing.SetRealm(testing.NewUserRealm(keeperB))
	testing.SetOriginSend(chain.Coins{})
	idB, statusB := almanacdb.Submit(cross(cur), series, obsB, 501, "ref-b", shaOf('b'), 0)
	println("B blocked from surplus:", idB, statusB, statusB == almanactypes.StatusUnfunded)
	_, _, _, cok := almanacdb.GetCanonical(series, obsB)
	println("B's key absent (no write):", !cok)
	println("keeperB paid nothing:", rb.GetCoin(keeperB, "ugnot") == 0)
	println("surplus untouched:", rb.GetCoin(almanacAddr, "ugnot") == 500000)

	// The correction funding gate uses the same allocated-reserves rule.
	idC, statusC := almanacdb.Submit(cross(cur), series, base, 600, "corr-ref", shaOf('c'), 1)
	println("correction blocked too:", idC, statusC, statusC == almanactypes.StatusUnfunded)
	_, _, _, _, cok2 := almanacdb.Corrections(series, base, 0)
	println("no correction written:", !cok2)

	// The volunteer path still writes, unpaid, while the surplus is
	// locked: it draws nothing from the surplus either.
	obsV := base - 51
	idV, statusV := almanacdb.SubmitVolunteer(cross(cur), series, obsV, 700, "ref-v", shaOf('d'), 0)
	println("volunteer writes unpaid:", idV > 0, statusV == almanactypes.StatusInserted)
	println("volunteer drew nothing from surplus:",
		rb.GetCoin(keeperB, "ugnot") == 0 && rb.GetCoin(almanacAddr, "ugnot") == 500000)

	// Credit allocates the surplus: the series can pay again, and the
	// payment now comes out of the allocated reserves.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500000}})
	testing.IssueCoins(almanacAddr, chain.Coins{{Denom: "ugnot", Amount: 500000}})
	almanacdb.Credit(cross(cur), series)
	dep, paid, claimed, avail, _ = almanacdb.Fund(series)
	println("after credit: dep paid claimed avail:", dep, paid, claimed, avail)
	println("allocated reserves are the credited surplus:", paid-claimed == 500000)
	println("surplus still unallocated after credit:", rb.GetCoin(almanacAddr, "ugnot")-(paid-claimed) == 500000)

	obsF := base - 52
	testing.SetRealm(testing.NewUserRealm(keeperB))
	testing.SetOriginSend(chain.Coins{})
	idF, statusF := almanacdb.Submit(cross(cur), series, obsF, 800, "ref-f", shaOf('e'), 0)
	println("allocated reimbursement works:", idF > 0, statusF == almanactypes.StatusInserted)
	println("keeperB paid the stipend:", rb.GetCoin(keeperB, "ugnot") == 100000)
	println("realm paid from reserves:", rb.GetCoin(almanacAddr, "ugnot") == 900000)
	dep, paid, claimed, avail, _ = almanacdb.Fund(series)
	println("final fund: dep paid claimed avail:", dep, paid, claimed, avail)
	println("final invariant paid-claimed+unallocated==balance:",
		rb.GetCoin(almanacAddr, "ugnot")-(paid-claimed) == 500000 && paid-claimed == 400000)
}

// Output:
// drained fund: dep paid claimed avail ok: 5000000 5000000 5000000 0 true
// reserves zero: true
// realm balance zero: true
// keeperA reimbursed exactly 50x: true
// surplus is the whole realm balance: true
// surplus shows as available, still unallocated: true
// B blocked from surplus: 0 3 true
// B's key absent (no write): true
// keeperB paid nothing: true
// surplus untouched: true
// correction blocked too: 0 3 true
// no correction written: true
// volunteer writes unpaid: true true
// volunteer drew nothing from surplus: true
// after credit: dep paid claimed avail: 5000000 5500000 5000000 1000000
// allocated reserves are the credited surplus: true
// surplus still unallocated after credit: true
// allocated reimbursement works: true true
// keeperB paid the stipend: true
// realm paid from reserves: true
// final fund: dep paid claimed avail: 5000000 5500000 5100000 900000
// final invariant paid-claimed+unallocated==balance: true