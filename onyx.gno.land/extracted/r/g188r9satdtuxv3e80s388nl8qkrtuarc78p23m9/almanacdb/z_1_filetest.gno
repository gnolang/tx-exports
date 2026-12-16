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

func shaOf(c byte) string {
	s := ""
	for i := 0; i < 64; i++ {
		s += string(c)
	}
	return s
}

// A3 gate core: the conflicting first print, the duplicate contract, the
// no-second-reimbursement guarantee, and corrections leaving the canonical
// result unchanged. Every scenario here completes without aborting; the
// abort paths (correction cap, identical-to-original, wrong corrects ID)
// live in their own filetests because a panic ends the filetest.
func main(cur realm) {
	almanacAddr := chain.PackageAddress("gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanacdb")
	rb := banker.NewReadonlyBanker()

	ctx := testing.GetContext()
	ctx.Time = time.Unix(1796580000, 0)
	testing.SetContext(ctx)
	testing.SetHeight(200)

	obs := int64(1796576400)
	series := "z1-series"

	// Register.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	testing.IssueCoins(almanacAddr, chain.Coins{{Denom: "ugnot", Amount: 5000000}})
	almanacdb.Register(cross(cur), series, "Z1 A3 Gate", "Test Source",
		"https://example.test/z1", "u", 0, 0, 1500, 3600, 86400)

	// Keeper A posts the first print: value A = 500.
	testing.SetRealm(testing.NewUserRealm(keeperA))
	testing.SetOriginSend(chain.Coins{})
	idA, statusA := almanacdb.Submit(cross(cur), series, obs, 500,
		"wsv/kaub/W/1796576400", shaOf('a'), 0)
	println("A inserted:", idA, statusA, statusA == almanactypes.StatusInserted)
	println("A reimbursement to keeperA:", rb.GetCoin(keeperA, "ugnot"))

	// A3 GATE: Keeper B replays the SAME exact key with a different valid
	// value B = 501. The second write must return Duplicate, the original
	// must stay canonical, and no second reimbursement occurs.
	balBBefore := rb.GetCoin(keeperB, "ugnot")
	testing.SetRealm(testing.NewUserRealm(keeperB))
	testing.SetOriginSend(chain.Coins{})
	idB, statusB := almanacdb.Submit(cross(cur), series, obs, 501,
		"wsv/kaub/W/1796576400-CONFLICT", shaOf('b'), 0)
	println("B conflicting submit:", idB, statusB, statusB == almanactypes.StatusDuplicate)
	println("B got A's record ID (no new write):", idB == idA)
	println("keeperB balance unchanged (no 2nd reimbursement):",
		rb.GetCoin(keeperB, "ugnot") == balBBefore)
	println("keeperB still unreimbursed:", rb.GetCoin(keeperB, "ugnot") == 0)

	// The original stays canonical: value, anchor, record ID unchanged.
	v, anchor, rid, cok := almanacdb.GetCanonical(series, obs)
	println("canonical still A:", v, anchor, rid, cok, v == 500 && rid == idA)

	dep, paid, claimed, avail, ok := almanacdb.Fund(series)
	println("fund after conflict (claimed still 100000):",
		dep, paid, claimed, avail, ok, claimed == 100000)
	println("invariant holds after conflict:", paid-claimed == rb.GetCoin(almanacAddr, "ugnot"))

	// Correction by keeper A: must NOT change the canonical result.
	testing.SetRealm(testing.NewUserRealm(keeperA))
	testing.SetOriginSend(chain.Coins{})
	idC1, statusC1 := almanacdb.Submit(cross(cur), series, obs, 502,
		"wsv/kaub/W/1796576400-CORR1", shaOf('c'), idA)
	println("correction 1:", idC1, statusC1, statusC1 == almanactypes.StatusInserted)

	v2, _, rid2, _ := almanacdb.GetCanonical(series, obs)
	println("canonical unchanged after correction:", v2, rid2, v2 == 500 && rid2 == idA)

	cv, ca, cr, cc, cok3 := almanacdb.Corrections(series, obs, 0)
	println("corrections cursor 0:", cv, ca, cr, cc, cok3, cr == idC1 && cc == idA)

	// A correction never enters the market read path: GetLatest unchanged.
	lo, lv, la, lr, lok := almanacdb.GetLatest(series)
	println("latest unchanged after correction:", lo, lv, la, lr, lok, lo == obs && lv == 500)

	// Replay of the existing correction payload returns Duplicate and that
	// correction's ID (no new write).
	idReplay, statusReplay := almanacdb.Submit(cross(cur), series, obs, 502,
		"wsv/kaub/W/1796576400-CORR1", shaOf('c'), idA)
	println("correction replay:", idReplay, statusReplay,
		statusReplay == almanactypes.StatusDuplicate && idReplay == idC1)

	// Two more distinct corrections (total 3), all Inserted, canonical
	// still A. The cap abort itself is tested in z_2.
	testing.SetRealm(testing.NewUserRealm(keeperB))
	testing.SetOriginSend(chain.Coins{})
	idC2, stC2 := almanacdb.Submit(cross(cur), series, obs, 503, "ref-c2", shaOf('d'), idA)
	idC3, stC3 := almanacdb.Submit(cross(cur), series, obs, 504, "ref-c3", shaOf('e'), idA)
	println("corrections 2 and 3 inserted:", stC2 == almanactypes.StatusInserted,
		stC3 == almanactypes.StatusInserted)

	v3, _, rid3, _ := almanacdb.GetCanonical(series, obs)
	println("canonical still A after 3 corrections:", v3, rid3, v3 == 500 && rid3 == idA)

	// Corrections paginate by cursor: 0 -> C1 -> C2 -> C3 -> exhausted.
	_, _, p1, _, _ := almanacdb.Corrections(series, obs, 0)
	_, _, p2, _, _ := almanacdb.Corrections(series, obs, p1)
	_, _, p3, _, _ := almanacdb.Corrections(series, obs, p2)
	_, _, _, _, exhausted := almanacdb.Corrections(series, obs, p3)
	println("correction pagination:", p1 == idC1, p2 == idC2, p3 == idC3, !exhausted)

	// Render reading page shows the canonical row + linked corrections.
	r := almanacdb.Render("reading/" + series + "/1796576400")
	println("render reading links corrections:", strings.Contains(r, "Corrections"))
	println("render reading has no-change label:",
		strings.Contains(r, "do not change settlement"))

	// Final fund invariant; corrections never trigger reimbursement.
	dep, paid, claimed, avail, ok = almanacdb.Fund(series)
	println("final invariant paid-claimed==balance:",
		paid-claimed == rb.GetCoin(almanacAddr, "ugnot"))
	println("no reimbursement for corrections (claimed==100000):", claimed == 100000)
	println("keeperA paid exactly once:", rb.GetCoin(keeperA, "ugnot") == 100000)
}

// Output:
// A inserted: 1 1 true
// A reimbursement to keeperA: 100000
// B conflicting submit: 1 2 true
// B got A's record ID (no new write): true
// keeperB balance unchanged (no 2nd reimbursement): true
// keeperB still unreimbursed: true
// canonical still A: 500 200 1 true true
// fund after conflict (claimed still 100000): 5000000 5000000 100000 4900000 true true
// invariant holds after conflict: true
// correction 1: 2 1 true
// canonical unchanged after correction: 500 1 true
// corrections cursor 0: 502 200 2 1 true true
// latest unchanged after correction: 1796576400 500 200 1 true true
// correction replay: 2 2 true
// corrections 2 and 3 inserted: true true
// canonical still A after 3 corrections: 500 1 true
// correction pagination: true true true true
// render reading links corrections: true
// render reading has no-change label: true
// final invariant paid-claimed==balance: true
// no reimbursement for corrections (claimed==100000): true
// keeperA paid exactly once: true
