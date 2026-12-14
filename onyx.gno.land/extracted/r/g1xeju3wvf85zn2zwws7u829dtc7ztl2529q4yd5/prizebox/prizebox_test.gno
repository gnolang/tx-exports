package prizebox

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/sealbox"
)

var sealboxAddr = chain.PackageAddress("gno.land/r/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/sealbox")

// carryOver restores the coins Sealbox held when the previous test ended;
// gno test gives each Test function a fresh bank but keeps realm state.
func carryOver() {
	held := banker.NewReadonlyBanker().GetCoin(sealboxAddr, "ugnot")
	if held < sealbox.Total() {
		testing.IssueCoins(sealboxAddr, chain.NewCoins(chain.NewCoin("ugnot", sealbox.Total()-held)))
	}
}

// pay simulates the coins of a `maketx call -send` to the sealbox realm.
// Tests set the caller themselves: testing.SetRealm only affects the frame
// that calls it.
func pay(amount int64) {
	coins := chain.Coins{{Denom: "ugnot", Amount: amount}}
	testing.IssueCoins(sealboxAddr, coins)
	testing.SetOriginSend(coins)
}

func balance(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }

func TestRaffle(cur realm, t *testing.T) {
	carryOver()
	host := testutils.TestAddress("host")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetRealm(testing.NewUserRealm(host))
	pay(2000000)
	boxID := sealbox.Seal(cross(cur), "raffle prize", 0)

	uassert.AbortsContains(t, cur, "caller is not token owner or approved", func() { Start(cross(cur), boxID, 20) })
	sealbox.Approve(cross(cur), Address(), tok(boxID))
	uassert.AbortsWithMessage(t, cur, "entryBlocks must be between 10 and 120960", func() { Start(cross(cur), boxID, 5) })
	id := Start(cross(cur), boxID, 20)
	uassert.Equal(t, Address(), sealbox.OwnerOf(tok(boxID)))

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "you do not own this box", func() { Start(cross(cur), boxID, 20) })
	uassert.AbortsWithMessage(t, cur, "entry is still open", func() { Draw(cross(cur), id) })
	Enter(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "already entered", func() { Enter(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(carol))
	Enter(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(host))
	uassert.AbortsWithMessage(t, cur, "the host cannot enter", func() { Enter(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "cannot cancel after someone has entered", func() { Cancel(cross(cur), id) })

	testing.SkipHeights(20)
	late := testutils.TestAddress("late")
	testing.SetRealm(testing.NewUserRealm(late))
	uassert.AbortsWithMessage(t, cur, "entry has closed", func() { Enter(cross(cur), id) })

	// Anyone can settle once entry closes; the host cannot stall it.
	winner := Draw(cross(cur), id)
	uassert.True(t, winner == bob || winner == carol)
	uassert.Equal(t, winner, sealbox.OwnerOf(tok(boxID)), "the box goes to the winner unopened")
	w, ok := Winner(id)
	uassert.True(t, ok)
	uassert.Equal(t, winner, w)
	uassert.AbortsWithMessage(t, cur, "raffle has ended", func() { Draw(cross(cur), id) })

	// The winner opens it like any box.
	before := balance(winner)
	testing.SetRealm(testing.NewUserRealm(winner))
	sealbox.Open(cross(cur), boxID)
	uassert.Equal(t, before+2000000, balance(winner))
	out := Render("")
	uassert.True(t, strings.Contains(out, "won by [") && strings.Contains(out, "sealbox:owner/"+winner.String()), out)
	uassert.True(t, strings.Contains(out, "| opened |"), out)
}

func TestNobodyEnters(cur realm, t *testing.T) {
	carryOver()
	host := testutils.TestAddress("host-empty")
	testing.SetRealm(testing.NewUserRealm(host))
	pay(1000000)
	boxID := sealbox.Seal(cross(cur), "", 0)
	sealbox.Approve(cross(cur), Address(), tok(boxID))
	id := Start(cross(cur), boxID, 10)

	testing.SkipHeights(10)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("passer-by")))
	winner := Draw(cross(cur), id)
	uassert.Equal(t, address(""), winner)
	uassert.Equal(t, host, sealbox.OwnerOf(tok(boxID)), "an empty raffle returns the box")
	uassert.True(t, strings.Contains(Render(""), "returned to host"))
}

func TestCancel(cur realm, t *testing.T) {
	carryOver()
	host := testutils.TestAddress("host-cancel")
	testing.SetRealm(testing.NewUserRealm(host))
	pay(1000000)
	boxID := sealbox.Seal(cross(cur), "", 0)
	sealbox.Approve(cross(cur), Address(), tok(boxID))
	id := Start(cross(cur), boxID, 50)

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("other-cancel")))
	uassert.AbortsWithMessage(t, cur, "only the host can cancel", func() { Cancel(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(host))
	Cancel(cross(cur), id)
	uassert.Equal(t, host, sealbox.OwnerOf(tok(boxID)))
	uassert.AbortsWithMessage(t, cur, "raffle has ended", func() { Enter(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "raffle not found", func() { Enter(cross(cur), 99) })
}
