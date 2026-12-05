package pickproof

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/g1v4v3y2zv9dj4vn7m3ye89gpksll63263fwm28z/fairdraw/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1v4v3y2zv9dj4vn7m3ye89gpksll63263fwm28z/drand/v0"
)

// Pattern used throughout (same as gno's own r/gnops/valopers tests):
// testing.SetRealm must be called in the SAME function that makes the
// cross(cur) call, because it only overrides the caller of that frame.

// drand evmnet round 1 (a real beacon). Test block time predates evmnet
// genesis, so a request made in tests is pinned to round 1.
const sig1 = "11f812d738a36b2210dc88c2d635ad8039588205f42445d6de09e6530165c3462a23aca348c84badcf8df5321ac24577b7963d5b0d780bc4626baedb45cde373"

// The same signature with one byte changed: must be rejected.
const badSig = "11f812d738a36b2210dc88c2d635ad8039588205f42445d6de09e6530165c3462a23aca348c84badcf8df5321ac24577b7963d5b0d780bc4626baedb45cde374"

const oneGNOT = int64(1000000)

var (
	organiser = testutils.TestAddress("organiser")
	alice     = testutils.TestAddress("alice")
	bob       = testutils.TestAddress("bob")
	carol     = testutils.TestAddress("carol")
	dave      = testutils.TestAddress("dave")
	relayer   = testutils.TestAddress("relayer")
)

// pay sets the coins attached to the next call (context-wide, any frame).
func pay(amount int64) {
	if amount > 0 {
		testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", amount)})
	} else {
		testing.SetOriginSend(chain.Coins{})
	}
}

// Runs first on purpose: drand round 1 must not be delivered yet.
func TestCancelStuckRefundsEveryone(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(organiser))
	id := CreateRound(cross(cur), "Relayer never came", "", "Giveaway", "", 1, 0, oneGNOT, 1, 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(oneGNOT)
	Enter(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bob))
	pay(oneGNOT)
	Enter(cross(cur), id)
	pay(0)

	testing.SkipHeights(13)
	testing.SetRealm(testing.NewUserRealm(relayer))
	Close(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "randomness timeout has not passed", func() { CancelStuck(cross(cur), id) })

	testing.SkipHeights(17281) // > 24h at 5s per block
	testing.SetRealm(testing.NewUserRealm(relayer))
	CancelStuck(cross(cur), id)
	r := mustGet(id)
	uassert.Equal(t, "Cancelled", r.State.String())
	uassert.AbortsWithMessage(t, cur, "round is not waiting for randomness", func() { Draw(cross(cur), id) })
	uassert.Equal(t, oneGNOT, Owed(id, alice))
	uassert.Equal(t, oneGNOT, Owed(id, bob))
}

func TestFullLifecycleWithDraw(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(organiser))
	id := CreateRound(cross(cur), "Builder whitelist", "test round", "Giveaway", "", 2, 0, oneGNOT, 1, 1)

	testing.SetRealm(testing.NewUserRealm(alice))
	pay(oneGNOT)
	Enter(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bob))
	pay(oneGNOT)
	Enter(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	pay(oneGNOT)
	Enter(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(dave))
	pay(oneGNOT)
	Enter(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(alice))
	pay(oneGNOT)
	uassert.AbortsWithMessage(t, cur, "this address has already entered", func() { Enter(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("erin")))
	pay(5)
	uassert.AbortsContains(t, cur, "send exactly", func() { Enter(cross(cur), id) })
	pay(0)

	testing.SetRealm(testing.NewUserRealm(relayer))
	uassert.AbortsWithMessage(t, cur, "registration is still open", func() { Close(cross(cur), id) })

	testing.SkipHeights(13) // 65s > 1 minute of registration

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("late")))
	pay(oneGNOT)
	uassert.AbortsWithMessage(t, cur, "registration is closed", func() { Enter(cross(cur), id) })
	pay(0)

	testing.SetRealm(testing.NewUserRealm(relayer))
	Close(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "round is not open", func() { Close(cross(cur), id) })

	r := mustGet(id)
	uassert.Equal(t, "AwaitingRandomness", r.State.String())
	uassert.Equal(t, uint64(1), r.DrandRound)
	uassert.AbortsContains(t, cur, "randomness not delivered yet", func() { Draw(cross(cur), id) })

	// A tampered beacon is rejected by r/drand; the round stays waiting.
	uassert.AbortsContains(t, cur, "invalid", func() { drand.Submit(cross(cur), 1, badSig) })
	uassert.AbortsContains(t, cur, "randomness not delivered yet", func() { Draw(cross(cur), id) })

	drand.Submit(cross(cur), 1, sig1)
	Draw(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "round is not waiting for randomness", func() { Draw(cross(cur), id) })

	// The on-chain order equals an independent fairdraw run on the same inputs.
	rnd := drand.MustGet(r.RequestID)
	want := fairdraw.Draw(rnd, id, []string{alice.String(), bob.String(), carol.String(), dave.String()}, 2)
	for i, a := range r.Order {
		uassert.Equal(t, want.Ordered[i], a.String())
	}
	uassert.Equal(t, "Claiming", r.State.String())

	first, second, third, fourth := r.Order[0], r.Order[1], r.Order[2], r.Order[3]

	testing.SetRealm(testing.NewUserRealm(third))
	uassert.AbortsWithMessage(t, cur, "you have no open offer in this round", func() { Claim(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(first))
	Claim(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "you have no open offer in this round", func() { Claim(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "claim deadline has not passed", func() { Advance(cross(cur), id) })

	// second never claims: after the deadline the slot rolls to third.
	testing.SkipHeights(13)
	testing.SetRealm(testing.NewUserRealm(second))
	uassert.AbortsContains(t, cur, "claim deadline has passed", func() { Claim(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(relayer))
	Advance(cross(cur), id)
	uassert.Equal(t, 2, r.OfferBatch[2])
	testing.SetRealm(testing.NewUserRealm(second))
	uassert.AbortsWithMessage(t, cur, "you have no open offer in this round", func() { Claim(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(third))
	Claim(cross(cur), id)
	uassert.Equal(t, "Completed", r.State.String())

	// Payouts: second forfeits 1 GNOT, shared by the two claimed winners.
	uassert.Equal(t, oneGNOT+oneGNOT/2, Owed(id, first))
	uassert.Equal(t, int64(0), Owed(id, second))
	uassert.Equal(t, oneGNOT+oneGNOT/2, Owed(id, third))
	uassert.Equal(t, oneGNOT, Owed(id, fourth))

	realmAddr := chain.PackageAddress("gno.land/r/g1v4v3y2zv9dj4vn7m3ye89gpksll63263fwm28z/pickproof/v0")
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 4*oneGNOT)})
	testing.SetRealm(testing.NewUserRealm(first))
	Withdraw(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "already withdrawn", func() { Withdraw(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(second))
	uassert.AbortsWithMessage(t, cur, "nothing to withdraw", func() { Withdraw(cross(cur), id) })

	out := Render(id)
	uassert.True(t, strings.Contains(out, "Builder whitelist"), out)
	uassert.True(t, strings.Contains(out, r.Seed), out)
	js := RoundJSON(id)
	uassert.True(t, strings.Contains(js, `"seed":"`+r.Seed+`"`), js)
	uassert.True(t, strings.Contains(js, `"state":"Completed"`), js)
	uassert.True(t, strings.Contains(EntriesOfJSON(first), `"slot":"claimed"`))
}

func TestEveryoneOfferedWhenFewEntries(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(organiser))
	id := CreateRound(cross(cur), "Small round", "", "Giveaway", "", 3, 0, 0, 1, 1)
	pay(0)
	testing.SetRealm(testing.NewUserRealm(alice))
	Enter(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bob))
	Enter(cross(cur), id)

	testing.SkipHeights(13)
	testing.SetRealm(testing.NewUserRealm(relayer))
	Close(cross(cur), id)
	r := mustGet(id)
	uassert.False(t, r.NeedsDraw)
	uassert.Equal(t, "Claiming", r.State.String())
	uassert.Equal(t, alice.String(), r.Order[0].String()) // registration order

	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bob))
	Claim(cross(cur), id)
	uassert.Equal(t, "Completed", r.State.String())
	uassert.AbortsWithMessage(t, cur, "nothing to withdraw", func() { Withdraw(cross(cur), id) })
}

func TestBelowMinimumIsCancelledWithRefunds(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(organiser))
	id := CreateRound(cross(cur), "Needs three", "", "Giveaway", "", 1, 3, oneGNOT, 1, 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	pay(oneGNOT)
	Enter(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bob))
	pay(oneGNOT)
	Enter(cross(cur), id)
	pay(0)

	testing.SkipHeights(13)
	testing.SetRealm(testing.NewUserRealm(relayer))
	Close(cross(cur), id)
	r := mustGet(id)
	uassert.Equal(t, "Cancelled", r.State.String())
	uassert.Equal(t, oneGNOT, Owed(id, alice))
	uassert.Equal(t, oneGNOT, Owed(id, bob))
	uassert.PanicsContains(t, cur, "invalid state transition", func() { transition(r, StateClaiming) })
}

func TestEmptyRoundIsCancelled(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(organiser))
	id := CreateRound(cross(cur), "Nobody came", "", "Giveaway", "", 1, 0, oneGNOT, 1, 1)
	testing.SkipHeights(13)
	testing.SetRealm(testing.NewUserRealm(relayer))
	Close(cross(cur), id)
	r := mustGet(id)
	uassert.Equal(t, "Cancelled", r.State.String())
	uassert.Equal(t, "no entries", r.CancelReason)
}

func TestCreateRoundValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(organiser))
	uassert.AbortsWithMessage(t, cur, "title is required", func() { CreateRound(cross(cur), "  ", "", "", "", 1, 0, 0, 1, 1) })
	uassert.AbortsContains(t, cur, "slots must be between", func() { CreateRound(cross(cur), "x", "", "", "", 0, 0, 0, 1, 1) })
	uassert.AbortsContains(t, cur, "minimum entries", func() { CreateRound(cross(cur), "x", "", "", "", 1, -1, 0, 1, 1) })
	uassert.AbortsContains(t, cur, "deposit must be between", func() { CreateRound(cross(cur), "x", "", "", "", 1, 0, -1, 1, 1) })
	uassert.AbortsContains(t, cur, "registration must last", func() { CreateRound(cross(cur), "x", "", "", "", 1, 0, 0, 0, 1) })
	uassert.AbortsContains(t, cur, "claim window must last", func() { CreateRound(cross(cur), "x", "", "", "", 1, 0, 0, 1, 0) })
}

func TestListingAndRender(cur realm, t *testing.T) {
	uassert.True(t, strings.Contains(Render(""), "# PickProof"))
	uassert.True(t, strings.Contains(Render("999"), "Round not found"))
	uassert.True(t, strings.Contains(Render("abc"), "Round not found"))
	uassert.True(t, strings.Contains(RoundsJSON(0, 10), `"rounds":[`))
}
