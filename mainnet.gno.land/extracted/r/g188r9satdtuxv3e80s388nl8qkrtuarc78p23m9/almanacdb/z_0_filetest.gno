// PKGPATH: gno.land/r/dev/almanac/main

package main

import (
	"chain"
	"chain/banker"
	"strings"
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

// shaOf builds a deterministic 64-char lowercase-hex payload SHA.
func shaOf(c byte) string {
	s := ""
	for i := 0; i < 64; i++ {
		s += string(c)
	}
	return s
}

func main(cur realm) {
	almanacAddr := chain.PackageAddress("gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanacdb")
	rb := banker.NewReadonlyBanker()

	// Deterministic block time and height.
	ctx := testing.GetContext()
	ctx.Time = time.Unix(1796580000, 0)
	testing.SetContext(ctx)
	testing.SetHeight(100)

	// On-the-hour observation within the series maximum age.
	obs := int64(1796576400)
	series := "z0-series"

	// --- Register with the 5,000,000 ugnot minimum deposit. ---
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	// Simulate the VM crediting the send envelope to the realm address.
	testing.IssueCoins(almanacAddr, chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	almanacdb.Register(cross(cur), series, "Z0 Test Series", "Test Source",
		"https://example.test/z0", "u", 0, 0, 1500, 3600, 86400)

	dep, paid, claimed, avail, ok := almanacdb.Fund(series)
	println("fund after register:", dep, paid, claimed, avail, ok)

	dec, rmin, rmax, per, age, rok := almanacdb.GetSeriesRules(series)
	println("series rules:", dec, rmin, rmax, per, age, rok)

	// --- Keeper A posts the first print. ---
	testing.SetRealm(testing.NewUserRealm(keeperA))
	testing.SetOriginSend(chain.Coins{})
	idA, statusA := almanacdb.Submit(cross(cur), series, obs, 500,
		"wsv/kaub/W/1796576400", shaOf('a'), 0)
	println("submit A:", idA, statusA, statusA == almanactypes.StatusInserted)

	v, anchor, rid, cok := almanacdb.GetCanonical(series, obs)
	println("canonical:", v, anchor, rid, cok)
	lo, lv, la, lr, lok := almanacdb.GetLatest(series)
	println("latest:", lo, lv, la, lr, lok)

	println("keeperA balance after reimbursement:", rb.GetCoin(keeperA, "ugnot"))
	println("almanac balance:", rb.GetCoin(almanacAddr, "ugnot"))
	dep, paid, claimed, avail, ok = almanacdb.Fund(series)
	println("fund after insert:", dep, paid, claimed, avail, ok)
	println("invariant paid-claimed==balance (single series, no surplus):",
		paid-claimed == rb.GetCoin(almanacAddr, "ugnot"))

	// LatestCorrections with no corrections: exhausted.
	lo2, lv2, la2, lr2, lc2, lok2 := almanacdb.LatestCorrections(series, 0)
	println("latest corrections empty:", lo2, lv2, la2, lr2, lc2, lok2)

	// --- Render pages. ---
	r := almanacdb.Render("series/" + series)
	println("render series len>0:", len(r) > 0)
	println("render series has title:", strings.Contains(r, "Z0 Test Series"))
	println("render series has journal header:", strings.Contains(r, "Journal"))
	println("render series has original row:", strings.Contains(r, "original"))
	r2 := almanacdb.Render("reading/" + series + "/1796576400")
	println("render reading has canonical:", strings.Contains(r2, "Canonical first print"))
	println("render reading no corrections:", strings.Contains(r2, "No corrections"))
	println("render root:", strings.Contains(almanacdb.Render(""), "Almanac"))
	println("render shows creator:", strings.Contains(r, creator.String()))
	println("render malformed rejected:", strings.Contains(almanacdb.Render("bogus/path/here"), "unknown path"))
	println("render bad obs rejected:", strings.Contains(almanacdb.Render("reading/"+series+"/notanumber"), "malformed"))

	// --- Unknown series getters. ---
	_, _, _, _, yok := almanacdb.Fund("no-such-series")
	println("fund unknown series:", yok)
	_, _, _, _, _, uok := almanacdb.GetSeriesRules("no-such-series")
	println("rules unknown series:", uok)
	_, _, _, ucore := almanacdb.GetCanonical("no-such-series", obs)
	println("canonical unknown series:", ucore)
}

// Output:
// fund after register: 5000000 5000000 0 5000000 true
// series rules: 0 0 1500 3600 86400 true
// submit A: 1 1 true
// canonical: 500 100 1 true
// latest: 1796576400 500 100 1 true
// keeperA balance after reimbursement: 100000
// almanac balance: 4900000
// fund after insert: 5000000 5000000 100000 4900000 true
// invariant paid-claimed==balance (single series, no surplus): true
// latest corrections empty: 0 0 0 0 0 false
// render series len>0: true
// render series has title: true
// render series has journal header: true
// render series has original row: true
// render reading has canonical: true
// render reading no corrections: true
// render root: true
// render shows creator: true
// render malformed rejected: true
// render bad obs rejected: true
// fund unknown series: false
// rules unknown series: false
// canonical unknown series: false
