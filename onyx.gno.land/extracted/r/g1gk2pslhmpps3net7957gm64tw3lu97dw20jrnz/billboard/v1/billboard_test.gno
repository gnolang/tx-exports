package billboard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const unit = 1_000_000

var (
	alice = testutils.TestAddress("bb-alice")
	bob   = testutils.TestAddress("bb-bob")
	carol = testutils.TestAddress("bb-carol")
	self  = chain.PackageAddress("gno.land/r/g1gk2pslhmpps3net7957gm64tw3lu97dw20jrnz/billboard/v1")
)

func bal(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }

func TestBillboardSlot(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	id := OpenSlot(cross(cur))
	uassert.AbortsContains(t, cur, "still running", func() { OpenSlot(cross(cur)) })

	// alice 7 GNOT (deposit 10), bob 4 GNOT (deposit 5)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 10*unit)})
	testing.IssueCoins(self, chain.Coins{chain.NewCoin("ugnot", 10*unit)})
	Commit(cross(cur), id, HashFor(id, 7*unit, "a", alice))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 5*unit)})
	testing.IssueCoins(self, chain.Coins{chain.NewCoin("ugnot", 5*unit)})
	Commit(cross(cur), id, HashFor(id, 4*unit, "b", bob))
	testing.SetOriginSend(nil)
	uassert.True(t, strings.Contains(Render("api/state"), `"phase":"commit"`))

	testing.SkipHeights(61 * 12) // past commit
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, 7*unit, "a")
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, 4*unit, "b")

	testing.SkipHeights(31 * 12) // past reveal
	testing.SetRealm(testing.NewUserRealm(carol))
	before := bal(Beneficiary)
	Settle(cross(cur), id)
	uassert.Equal(t, before+4*unit, bal(Beneficiary), "Vickrey: second price goes to the project")

	uassert.AbortsContains(t, cur, "only the winner", func() { SetMessage(cross(cur), id, "hi", "") })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "https://", func() { SetMessage(cross(cur), id, "hi", "javascript:alert(1)") })
	uassert.AbortsContains(t, cur, "not allowed", func() { SetMessage(cross(cur), id, "hi", "https://x.io/a)b") })
	SetMessage(cross(cur), id, "Gnomes drink *free* at [Alice's]!", "https://example.com/tavern")

	board := Render("")
	uassert.True(t, strings.Contains(board, `Gnomes drink \*free\* at \[Alice's\]\!`), board)
	uassert.True(t, strings.Contains(board, "(https://example.com/tavern)"), board)
	uassert.True(t, strings.Contains(Render("api/state"), `"showing":{"text":"Gnomes drink *free* at [Alice's]!"`))

	Claim(cross(cur), id)
	uassert.Equal(t, int64(6*unit), bal(alice)) // 10 - 4
	testing.SetRealm(testing.NewUserRealm(bob))
	Claim(cross(cur), id)
	uassert.Equal(t, int64(5*unit), bal(bob))
	uassert.Equal(t, int64(0), bal(self))

	// next slot can open; message keeps showing for 24h, then disappears
	testing.SetRealm(testing.NewUserRealm(carol))
	OpenSlot(cross(cur))
	_, _, _, _, ok := Current()
	uassert.True(t, ok)
	testing.SkipHeights(25 * 60 * 12)
	_, _, _, _, ok = Current()
	uassert.False(t, ok)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "no longer showing", func() { SetMessage(cross(cur), id, "late", "") })
}
