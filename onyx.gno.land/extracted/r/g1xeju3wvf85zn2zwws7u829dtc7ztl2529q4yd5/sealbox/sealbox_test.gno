package sealbox

import (
	"chain"
	"chain/banker"
	"encoding/base64"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var pkgAddr = chain.PackageAddress("gno.land/r/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/sealbox")

func balance(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }

func ugnot(n int64) chain.Coins { return chain.Coins{{Denom: "ugnot", Amount: n}} }

// pay simulates the coins of a `maketx call -send`: they land at the realm
// and OriginSend describes them. Tests set the caller themselves, because
// testing.SetRealm only affects the frame that calls it.
func pay(amount int64) {
	testing.IssueCoins(pkgAddr, ugnot(amount))
	testing.SetOriginSend(ugnot(amount))
}

func solvent() bool { return balance(pkgAddr) >= Total() }

// carryOver restores the coins the realm held when the previous test
// ended. gno test gives each Test function a fresh bank but keeps realm
// state, while on chain both carry over. Only a shortfall is added, so a
// realm that really lost coins inside a test still fails.
func carryOver() {
	if held := balance(pkgAddr); held < Total() {
		testing.IssueCoins(pkgAddr, ugnot(Total()-held))
	}
}

func TestSealPassOnOpen(cur realm, t *testing.T) {
	carryOver()
	a := testutils.TestAddress("a-flow")
	b := testutils.TestAddress("b-flow")
	c := testutils.TestAddress("c-flow")

	testing.SetRealm(testing.NewUserRealm(a))
	pay(5000000)
	id := Seal(cross(cur), "for dinner", 0)
	tok := tid(id)
	uassert.Equal(t, a, OwnerOf(tok))
	amt, ok := Contents(id)
	uassert.True(t, ok)
	uassert.Equal(t, int64(5000000), amt)

	// It changes hands twice; the coins never move.
	held := balance(pkgAddr)
	testing.SetRealm(testing.NewUserRealm(a))
	TransferFrom(cross(cur), a, b, tok)
	testing.SetRealm(testing.NewUserRealm(b))
	TransferFrom(cross(cur), b, c, tok)
	uassert.Equal(t, c, OwnerOf(tok))
	uassert.Equal(t, held, balance(pkgAddr))

	testing.SetRealm(testing.NewUserRealm(a))
	uassert.AbortsWithMessage(t, cur, "only the box owner can open it", func() { Open(cross(cur), id) })

	before := balance(c)
	testing.SetRealm(testing.NewUserRealm(c))
	Open(cross(cur), id)
	uassert.Equal(t, before+5000000, balance(c))
	_, ok = Contents(id)
	uassert.False(t, ok)
	uassert.AbortsWithMessage(t, cur, "sealbox: box not found", func() { Open(cross(cur), id) })
	uassert.PanicsWithMessage(t, cur, "invalid token id", func() { OwnerOf(tok) })
	uassert.True(t, solvent())
}

func TestSealRefusals(cur realm, t *testing.T) {
	carryOver()
	a := testutils.TestAddress("a-refuse")
	testing.SetRealm(testing.NewUserRealm(a))
	count := TotalSupply()

	testing.SetOriginSend(ugnot(MinSeal - 1))
	uassert.AbortsWithMessage(t, cur, "sealbox: amount is below the minimum", func() { Seal(cross(cur), "", 0) })
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "attach a positive amount of ugnot and no other coin", func() { Seal(cross(cur), "", 0) })
	testing.SetOriginSend(chain.Coins{{Denom: "foo", Amount: MinSeal}})
	uassert.AbortsWithMessage(t, cur, "attach a positive amount of ugnot and no other coin", func() { Seal(cross(cur), "", 0) })
	testing.SetOriginSend(chain.Coins{{Denom: "foo", Amount: 1}, {Denom: "ugnot", Amount: MinSeal}})
	uassert.AbortsWithMessage(t, cur, "attach a positive amount of ugnot and no other coin", func() { Seal(cross(cur), "", 0) })
	testing.SetOriginSend(ugnot(MinSeal))
	uassert.AbortsWithMessage(t, cur, "sealbox: note is longer than 140 characters",
		func() { Seal(cross(cur), strings.Repeat("x", 141), 0) })
	uassert.AbortsWithMessage(t, cur, "sealbox: notBefore must be zero or a positive block height",
		func() { Seal(cross(cur), "", -1) })

	// A code realm or `maketx run` script cannot pay: OriginSend would not
	// prove the coins reached this realm.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/wrapper"))
	testing.SetOriginSend(ugnot(MinSeal))
	uassert.AbortsWithMessage(t, cur, "coins must be sent by a direct user call (maketx call)",
		func() { Seal(cross(cur), "", 0) })

	uassert.Equal(t, count, TotalSupply(), "no token minted by a refused seal")
}

func TestTopUp(cur realm, t *testing.T) {
	carryOver()
	a := testutils.TestAddress("a-topup")
	stranger := testutils.TestAddress("stranger-topup")
	testing.SetRealm(testing.NewUserRealm(a))
	pay(MinSeal)
	id := Seal(cross(cur), "", 0)

	testing.SetRealm(testing.NewUserRealm(stranger))
	pay(1)
	TopUp(cross(cur), id) // top-ups have no minimum
	testing.SetRealm(testing.NewUserRealm(a))
	pay(250000)
	TopUp(cross(cur), id)
	amt, _ := Contents(id)
	uassert.Equal(t, MinSeal+250001, amt)
	info, _ := Info(id)
	uassert.Equal(t, 2, info.TopUps)

	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginSend(ugnot(0))
	uassert.AbortsWithMessage(t, cur, "attach a positive amount of ugnot and no other coin", func() { TopUp(cross(cur), id) })
	testing.SetOriginSend(ugnot(5))
	uassert.AbortsWithMessage(t, cur, "sealbox: box not found", func() { TopUp(cross(cur), 999999) })
	uassert.True(t, solvent())
}

func TestOperatorCanMoveButNotOpen(cur realm, t *testing.T) {
	carryOver()
	a := testutils.TestAddress("a-op")
	op := testutils.TestAddress("operator-op")
	b := testutils.TestAddress("b-op")
	testing.SetRealm(testing.NewUserRealm(a))
	pay(MinSeal)
	id := Seal(cross(cur), "", 0)
	tok := tid(id)

	testing.SetRealm(testing.NewUserRealm(a))
	Approve(cross(cur), op, tok)
	uassert.Equal(t, op, GetApproved(tok))
	testing.SetRealm(testing.NewUserRealm(op))
	uassert.AbortsWithMessage(t, cur, "only the box owner can open it", func() { Open(cross(cur), id) })
	TransferFrom(cross(cur), a, b, tok)
	uassert.Equal(t, b, OwnerOf(tok))

	// Approval is cleared on transfer.
	uassert.AbortsWithMessage(t, cur, "caller is not token owner or approved",
		func() { TransferFrom(cross(cur), b, op, tok) })

	// An operator for all of b's tokens can move but not open either.
	testing.SetRealm(testing.NewUserRealm(b))
	SetApprovalForAll(cross(cur), op, true)
	uassert.True(t, IsApprovedForAll(b, op))
	testing.SetRealm(testing.NewUserRealm(op))
	uassert.AbortsWithMessage(t, cur, "only the box owner can open it", func() { Open(cross(cur), id) })
	TransferFrom(cross(cur), b, a, tok)
	uassert.Equal(t, a, OwnerOf(tok))
}

func TestNotBefore(cur realm, t *testing.T) {
	carryOver()
	a := testutils.TestAddress("a-lock")
	lockAt := testing.GetContext().Height + 10
	testing.SetRealm(testing.NewUserRealm(a))
	pay(MinSeal)
	id := Seal(cross(cur), "locked gift", lockAt)
	testing.SetRealm(testing.NewUserRealm(a))
	uassert.AbortsWithMessage(t, cur, "sealbox: box cannot be opened before its not-before height", func() { Open(cross(cur), id) })
	uassert.Equal(t, a, OwnerOf(tid(id)), "a refused open keeps the token")
	uassert.True(t, strings.Contains(Render("box/"+str(id)), "Locked until block"))

	testing.SkipHeights(10)
	testing.SetRealm(testing.NewUserRealm(a))
	Open(cross(cur), id)
	_, ok := Contents(id)
	uassert.False(t, ok)
}

func TestNoBurnWithoutOpen(cur realm, t *testing.T) {
	carryOver()
	// The realm exposes no Burn, and a transfer to an invalid address is
	// refused, so a token cannot vanish while its box holds coins.
	a := testutils.TestAddress("a-burn")
	testing.SetRealm(testing.NewUserRealm(a))
	pay(MinSeal)
	id := Seal(cross(cur), "", 0)
	testing.SetRealm(testing.NewUserRealm(a))
	uassert.AbortsWithMessage(t, cur, "invalid address",
		func() { TransferFrom(cross(cur), a, address(""), tid(id)) })
	uassert.AbortsWithMessage(t, cur, "cannot send transfer to self",
		func() { TransferFrom(cross(cur), a, a, tid(id)) })

	// Addresses that could never act on the box are refused: the realm
	// itself, and an all-capitals address that no caller can match.
	uassert.AbortsWithMessage(t, cur, "cannot send a box to the Sealbox realm",
		func() { TransferFrom(cross(cur), a, pkgAddr, tid(id)) })
	upper := address(strings.ToUpper(testutils.TestAddress("b-burn").String()))
	uassert.AbortsWithMessage(t, cur, "address must be lowercase",
		func() { TransferFrom(cross(cur), a, upper, tid(id)) })
	uassert.AbortsWithMessage(t, cur, "address must be lowercase",
		func() { Approve(cross(cur), upper, tid(id)) })
	uassert.AbortsWithMessage(t, cur, "address must be lowercase",
		func() { SetApprovalForAll(cross(cur), upper, true) })
	uassert.Equal(t, a, OwnerOf(tid(id)))
}

// TestCoinsHeldAtLeastCoinsSealed runs 200 pseudo-random seals, top-ups,
// transfers and opens, and checks after every step that the realm holds at
// least what its boxes promise and that the promise equals the sum of boxes.
func TestCoinsHeldAtLeastCoinsSealed(cur realm, t *testing.T) {
	carryOver()
	users := []address{
		testutils.TestAddress("cons-0"), testutils.TestAddress("cons-1"),
		testutils.TestAddress("cons-2"), testutils.TestAddress("cons-3"),
	}
	base := Total() // boxes left by earlier tests stay untouched here
	var ids []uint64
	seed := uint64(42)
	next := func(n int) int {
		seed = seed*6364136223846793005 + 1442695040888963407
		return int((seed >> 33) % uint64(n))
	}
	for step := 0; step < 200; step++ {
		u := users[next(len(users))]
		switch op := next(4); {
		case op == 0 || len(ids) == 0:
			testing.SetRealm(testing.NewUserRealm(u))
			pay(MinSeal + int64(next(1000000)))
			ids = append(ids, Seal(cross(cur), "", 0))
		case op == 1:
			id := ids[next(len(ids))]
			amt := int64(1 + next(500000))
			if _, ok := Contents(id); ok { // opened boxes cannot be topped up
				testing.SetRealm(testing.NewUserRealm(u))
				pay(amt)
				TopUp(cross(cur), id)
			}
		case op == 2:
			id := ids[next(len(ids))]
			if _, ok := Contents(id); ok {
				owner := OwnerOf(tid(id))
				if owner != u {
					testing.SetRealm(testing.NewUserRealm(owner))
					TransferFrom(cross(cur), owner, u, tid(id))
				}
			}
		default:
			i := next(len(ids))
			id := ids[i]
			if _, ok := Contents(id); ok {
				owner := OwnerOf(tid(id))
				before := balance(owner)
				amt, _ := Contents(id)
				testing.SetRealm(testing.NewUserRealm(owner))
				Open(cross(cur), id)
				uassert.Equal(t, before+amt, balance(owner))
			}
		}
		if !solvent() {
			t.Fatalf("step %d: balance %d below boxed total %d", step, balance(pkgAddr), Total())
		}
		var sum int64
		for _, id := range ids {
			if amt, ok := Contents(id); ok {
				sum += amt
			}
		}
		if base+sum != Total() {
			t.Fatalf("step %d: boxes sum to %d but Total() is %d", step, base+sum, Total())
		}
	}
}

func TestRender(cur realm, t *testing.T) {
	carryOver()
	a := testutils.TestAddress("a-render")
	testing.SetRealm(testing.NewUserRealm(a))
	pay(1500000)
	id := Seal(cross(cur), "Happy *birthday* | friend", 0)
	home := Render("")
	uassert.True(t, strings.Contains(home, "# Sealbox"))
	uassert.True(t, strings.Contains(home, "[#"+str(id)+"]"), home)
	uassert.True(t, strings.Contains(home, "\\|"), "pipes in notes cannot break the table")

	page := Render("box/" + str(id))
	uassert.True(t, strings.Contains(page, "**1.5 GNOT**"), page)
	uassert.True(t, strings.Contains(page, "data:image/svg+xml;base64,"), "card is drawn")
	uassert.True(t, strings.Contains(page, "$help&func=Open&id="+str(id)))
	uassert.True(t, strings.Contains(page, "$help&func=TransferFrom&from="+a.String()))
	uassert.False(t, strings.Contains(page, "*birthday*"), "note is escaped")
	uassert.Equal(t, "a &lt;b&gt; &amp; &quot;c&quot;", xmlText(`a <b> & "c"`), "notes cannot break the SVG card")
	uassert.Equal(t, "Bon anniversaire, Zoé ✨", clip("Bon anniversaire, Zoé ✨", 23))
	uassert.Equal(t, "abcd…", clip("abcdefgh", 5))

	uassert.True(t, strings.Contains(Render("owner/"+a.String()), "[#"+str(id)+"]"))
	uassert.True(t, strings.Contains(Render("owner/nope"), "# Not found"))
	uassert.True(t, strings.Contains(Render("box/abc"), "# Not found"))
	uassert.True(t, strings.Contains(Render("box/0"), "# Not found"))
	uassert.True(t, strings.Contains(Render("elsewhere"), "# Not found"))
	uassert.Equal(t, "/r/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/sealbox:box/"+str(id), BoxURL(tid(id)))
	// TokenURI is the card as an image data URI, as Adena expects.
	uri := TokenURI(tid(id))
	prefix := "data:image/svg+xml;base64,"
	uassert.True(t, strings.HasPrefix(uri, prefix), uri)
	raw, err := base64.StdEncoding.DecodeString(uri[len(prefix):])
	uassert.NoError(t, err)
	uassert.True(t, strings.HasPrefix(string(raw), "<svg"), string(raw))
	uassert.True(t, strings.Contains(string(raw), "SEALBOX #"+str(id)), string(raw))

	testing.SetRealm(testing.NewUserRealm(a))
	Open(cross(cur), id)
	uassert.True(t, strings.Contains(Render("box/"+str(id)), "was opened"))
}
