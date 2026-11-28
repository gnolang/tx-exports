package bagiduit2

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"
)

// NOTE on test style: testing.SetRealm / SetOriginSend / IssueCoins
// are frame-scoped in the gno test harness, so they are always called
// inline in each test right before the realm call they set up —
// never through helper functions.

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

// Throwaway test addresses (generated locally with gnokey for these
// tests only; the keys were discarded and never funded).
var testAddrList = []string{
	"g1kvfa5errllhzm3l49vc5x07dse5smrzex0edcf", // 0
	"g1qrgkc0l7kx0vmhmtyxfzc6zvhvvy3asngpg08e", // 1
	"g18tnchqn6eyz8hqv2qdc4t8qarhqauprrjdjvv5", // 2
	"g1evxtdx99q8ekrcd95v5rhckwvls0vjg36sukep", // 3
	"g190gwequjzfsl2tlwd0jatdggfve4rj072wlqxx", // 4
	"g1lmfyajk2mh76lnzdug5p966wx3y7rx9t2tmd24", // 5
	"g1et3d7z6encecqz7rhwwsj62mkess9pt0qsame0", // 6
	"g1tcekuyf86w5eqe3j0xwzl9euz64zwgm9nep0fe", // 7
	"g19v9ky75a4nmd6ncrnlfmj0pw3px2cy3ypv30mr", // 8
	"g1sthnxpdzud8hqv5sxj2z8lc6yve9akh3a4atxy", // 9
	"g1au9qq69uzr5vg72wyjcvf42j68sutvegpzymrv", // 10
	"g1tn6vs0r87qpsyt4vq3pqmtwvzkn32ft9zxf2va", // 11
	"g1pnd4566lakdey9srzyrvmewkajm2y9etexgmgn", // 12
	"g1m99d8z86gru7q9268949azreudkhs0jl03exy0", // 13
	"g1c54qrnfp43c3nr4l8e0wq36gm0za2qz7u2eu3v", // 14
	"g1e0vka450ds3ttq3jmlm78gtx4tf9n26dgzkq3p", // 15
	"g15jkxm3lzwavzvrfjhpuktaypa9nz3ptw43hlxy", // 16
	"g193yuvqfnvjlkc9n4kwnlnx49qujd65xxxcds5v", // 17
	"g1t9hqc5zvpesvepqpzswdqtlu5f05fx7dczvl7m", // 18
	"g1ueljla43s8gsak6j7u88tk9rcl8dvn42m7n5dp", // 19
	"g13j3m4zukdd85jnwj49p3mq3uv4n624ss6vf9zg", // 20
	"g18mn80c6rysdhvuszyau9n4uqfrkzw3dx266qhf", // 21
	"g1q0q99t28axhqxjepx4elf2cgxma28fw7r8r4c6", // 22
	"g15nxrt3hjmrvyfng9qhjpudsj7uwh7f9h0fnygc", // 23
}

func taddr(i int) address { return address(testAddrList[i]) }

func pkgAddr() address {
	return chain.PackageAddress("gno.land/r/g1tmm4ttljqs2s2a2c5wlpnr54kjuswk4xlvswqt/bagiduit2")
}

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

func csvOf(addrs ...address) string {
	parts := make([]string, len(addrs))
	for i, a := range addrs {
		parts[i] = a.String()
	}
	return strings.Join(parts, ",")
}

// expectPanic asserts f aborts. Gno VM panics are not caught by
// recover(); the test framework's revive() builtin captures them.
// All realm entry points validate before mutating, so a revived
// panic leaves no partial state behind.
func expectPanic(t *testing.T, name string, f func()) {
	t.Helper()
	if r := revive(f); r == nil {
		t.Fatalf("%s: expected panic, got none", name)
	}
}

func eq(t *testing.T, name string, got, want int64) {
	t.Helper()
	if got != want {
		t.Fatalf("%s: got %d, want %d", name, got, want)
	}
}

// ---------------------------------------------------------------------------
// 1. CreateSplit validation
// ---------------------------------------------------------------------------

func TestCreateSplitValidation(cur realm, t *testing.T) {
	creator, r1, r2 := taddr(0), taddr(1), taddr(2)
	testing.SetRealm(testing.NewUserRealm(creator))

	expectPanic(t, "sum != 10000", func() {
		CreateSplit(cross(cur), "X", csvOf(r1, r2), "7000,2000")
	})
	expectPanic(t, "empty recipients", func() {
		CreateSplit(cross(cur), "X", "", "10000")
	})
	expectPanic(t, "zero bps", func() {
		CreateSplit(cross(cur), "X", csvOf(r1, r2), "0,10000")
	})
	expectPanic(t, "invalid address", func() {
		CreateSplit(cross(cur), "X", "not-an-address,"+r2.String(), "5000,5000")
	})
	expectPanic(t, "length mismatch", func() {
		CreateSplit(cross(cur), "X", csvOf(r1, r2), "10000")
	})
	expectPanic(t, "empty title", func() {
		CreateSplit(cross(cur), "  ", csvOf(r1), "10000")
	})

	// A valid split still works afterwards and records its creator.
	// (revive clears the realm override, so set it again inline.)
	testing.SetRealm(testing.NewUserRealm(creator))
	id := CreateSplit(cross(cur), "Valid", csvOf(r1, r2), "7000,3000")
	if splits[id].Creator != creator {
		t.Fatalf("creator not recorded: got %s want %s", splits[id].Creator, creator)
	}
}

// ---------------------------------------------------------------------------
// 2. Pay: exact 70/20/10 distribution
// ---------------------------------------------------------------------------

func TestPayExact(cur realm, t *testing.T) {
	creator, payer := taddr(3), taddr(4)
	r1, r2, r3 := taddr(5), taddr(6), taddr(7)

	testing.SetRealm(testing.NewUserRealm(creator))
	id := CreateSplit(cross(cur), "Warung Berkah", csvOf(r1, r2, r3), "7000,2000,1000")

	b1, b2, b3 := balance(r1), balance(r2), balance(r3)
	pkgBefore := balance(pkgAddr())

	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))
	testing.SetRealm(testing.NewUserRealm(payer))
	Pay(cross(cur), id)

	eq(t, "r1 delta", balance(r1)-b1, 3_500_000)
	eq(t, "r2 delta", balance(r2)-b2, 1_000_000)
	eq(t, "r3 delta", balance(r3)-b3, 500_000)
	eq(t, "total received", splits[id].TotalReceived, 5_000_000)
	eq(t, "payment count", splits[id].PaymentCount, 1)
	// Split is pass-through: the realm balance is unchanged overall.
	eq(t, "realm balance delta", balance(pkgAddr())-pkgBefore, 0)
}

// ---------------------------------------------------------------------------
// 3. Pay: rounding dust goes to the first recipient, total conserved
// ---------------------------------------------------------------------------

func TestPayDust(cur realm, t *testing.T) {
	creator, payer := taddr(8), taddr(9)
	r1, r2, r3 := taddr(10), taddr(11), taddr(12)

	testing.SetRealm(testing.NewUserRealm(creator))
	id := CreateSplit(cross(cur), "Dust", csvOf(r1, r2, r3), "7000,2000,1000")

	b1, b2, b3 := balance(r1), balance(r2), balance(r3)

	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin("ugnot", 101)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 101)))
	testing.SetRealm(testing.NewUserRealm(payer))
	Pay(cross(cur), id)

	d1, d2, d3 := balance(r1)-b1, balance(r2)-b2, balance(r3)-b3
	eq(t, "r1 gets floor + dust", d1, 71)
	eq(t, "r2 floor", d2, 20)
	eq(t, "r3 floor", d3, 10)
	eq(t, "conservation", d1+d2+d3, 101)
}

// ---------------------------------------------------------------------------
// 4. Pay with nothing sent panics
// ---------------------------------------------------------------------------

func TestPayNoSendPanics(cur realm, t *testing.T) {
	creator, r1 := taddr(13), taddr(14)

	testing.SetRealm(testing.NewUserRealm(creator))
	id := CreateSplit(cross(cur), "NoSend", csvOf(r1), "10000")

	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(creator))
	expectPanic(t, "pay without send", func() {
		Pay(cross(cur), id)
	})
	eq(t, "nothing recorded", splits[id].TotalReceived, 0)
}

// ---------------------------------------------------------------------------
// 5. Campaign success: target reached, Finalize distributes pro-rata
// ---------------------------------------------------------------------------

func TestCampaignSuccess(cur realm, t *testing.T) {
	creator := taddr(15)
	alice, bob := taddr(16), taddr(17)
	r1, r2, r3 := taddr(18), taddr(19), taddr(20)

	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(creator))
	id := CreateCampaign(cross(cur), "Galang Dana Mesin Kopi", 10_000_000, 100, csvOf(r1, r2, r3), "7000,2000,1000")
	eq(t, "deadline", campaigns[id].Deadline, 1100)

	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin("ugnot", 6_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 6_000_000)))
	testing.SetRealm(testing.NewUserRealm(alice))
	Contribute(cross(cur), id)

	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin("ugnot", 4_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 4_000_000)))
	testing.SetRealm(testing.NewUserRealm(bob))
	Contribute(cross(cur), id)

	eq(t, "total contributed", campaigns[id].TotalContributed, 10_000_000)
	eq(t, "alice contribution", ContributionOf(id, alice.String()), 6_000_000)

	b1, b2, b3 := balance(r1), balance(r2), balance(r3)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(creator))
	Finalize(cross(cur), id)

	eq(t, "r1 delta", balance(r1)-b1, 7_000_000)
	eq(t, "r2 delta", balance(r2)-b2, 2_000_000)
	eq(t, "r3 delta", balance(r3)-b3, 1_000_000)
	if CampaignStatus(id) != "finalized" {
		t.Fatalf("status: got %q want finalized", CampaignStatus(id))
	}

	expectPanic(t, "second finalize", func() {
		Finalize(cross(cur), id)
	})

	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin("ugnot", 1)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1)))
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(t, "contribute after finalize", func() {
		Contribute(cross(cur), id)
	})
}

// ---------------------------------------------------------------------------
// 6. Campaign failure: deadline passes below target, exact refunds
// ---------------------------------------------------------------------------

func TestCampaignRefund(cur realm, t *testing.T) {
	creator := taddr(21)
	alice, bob := taddr(22), taddr(23)
	r1 := taddr(2)

	testing.SetHeight(2000)
	testing.SetRealm(testing.NewUserRealm(creator))
	id := CreateCampaign(cross(cur), "Gagal Target", 10_000_000, 50, csvOf(r1), "10000")
	eq(t, "deadline", campaigns[id].Deadline, 2050)

	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin("ugnot", 3_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 3_000_000)))
	testing.SetRealm(testing.NewUserRealm(alice))
	Contribute(cross(cur), id)

	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin("ugnot", 2_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 2_000_000)))
	testing.SetRealm(testing.NewUserRealm(bob))
	Contribute(cross(cur), id)

	testing.SetHeight(2051)
	if CampaignStatus(id) != "refundable" {
		t.Fatalf("status: got %q want refundable", CampaignStatus(id))
	}

	aBefore := balance(alice)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(alice))
	Refund(cross(cur), id)
	eq(t, "alice refund", balance(alice)-aBefore, 3_000_000)
	eq(t, "alice contribution zeroed", ContributionOf(id, alice.String()), 0)

	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(t, "second refund", func() {
		Refund(cross(cur), id)
	})

	bBefore := balance(bob)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(bob))
	Refund(cross(cur), id)
	eq(t, "bob refund", balance(bob)-bBefore, 2_000_000)
}

// ---------------------------------------------------------------------------
// 7. Campaign timing / target guards
// ---------------------------------------------------------------------------

func TestCampaignGuards(cur realm, t *testing.T) {
	creator, alice, r1 := taddr(3), taddr(4), taddr(5)

	testing.SetHeight(3000)
	testing.SetRealm(testing.NewUserRealm(creator))

	// Campaign A reaches its target immediately.
	idA := CreateCampaign(cross(cur), "Guard A", 100, 10, csvOf(r1), "10000")
	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin("ugnot", 100)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100)))
	testing.SetRealm(testing.NewUserRealm(alice))
	Contribute(cross(cur), idA)

	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(t, "refund before deadline", func() {
		Refund(cross(cur), idA)
	})

	testing.SetHeight(3011)
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(t, "refund when target reached", func() {
		Refund(cross(cur), idA)
	})

	// Campaign B is created at height 3011 with deadline 3021.
	testing.SetRealm(testing.NewUserRealm(creator))
	idB := CreateCampaign(cross(cur), "Guard B", 1000, 10, csvOf(r1), "10000")
	testing.SetHeight(3022)
	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin("ugnot", 10)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 10)))
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(t, "contribute after deadline", func() {
		Contribute(cross(cur), idB)
	})
}

// ---------------------------------------------------------------------------
// 8. Render: index and detail pages reflect state
// ---------------------------------------------------------------------------

func TestRender(cur realm, t *testing.T) {
	creator, payer := taddr(6), taddr(7)
	r1, r2 := taddr(8), taddr(9)

	testing.SetHeight(4000)
	testing.SetRealm(testing.NewUserRealm(creator))
	sid := CreateSplit(cross(cur), "Render Split Unik", csvOf(r1, r2), "6000,4000")
	cid := CreateCampaign(cross(cur), "Render Campaign Unik", 777_000, 25, csvOf(r1, r2), "6000,4000")

	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.SetRealm(testing.NewUserRealm(payer))
	Pay(cross(cur), sid)

	index := Render("")
	if !strings.Contains(index, "Render Split Unik") {
		t.Fatalf("index missing split title:\n%s", index)
	}
	if !strings.Contains(index, "Render Campaign Unik") {
		t.Fatalf("index missing campaign title:\n%s", index)
	}

	sp := Render("split/" + strconv.FormatUint(sid, 10))
	if !strings.Contains(sp, "Render Split Unik") || !strings.Contains(sp, "1000") {
		t.Fatalf("split detail wrong:\n%s", sp)
	}

	cp := Render("campaign/" + strconv.FormatUint(cid, 10))
	if !strings.Contains(cp, "Render Campaign Unik") || !strings.Contains(cp, "777000") {
		t.Fatalf("campaign detail wrong:\n%s", cp)
	}

	if got := Render("bogus/path"); !strings.Contains(got, "Not found") {
		t.Fatalf("bogus path should render Not found, got:\n%s", got)
	}
}
