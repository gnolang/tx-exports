package callsign

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	adminAddr = testutils.TestAddress("admin")
	alice     = testutils.TestAddress("alice")
	bob       = testutils.TestAddress("bob")
	carol     = testutils.TestAddress("carol")
	mallory   = testutils.TestAddress("mallory")
	realmAddr = chain.PackageAddress(pkgPath())
)

func reset() {
	admin = adminAddr
	attestors = bptree.NewBPTree32()
	threshold = 1
	byUID, byHandle, byAddr, moves = bptree.NewBPTree32(), bptree.NewBPTree32(), bptree.NewBPTree32(), bptree.NewBPTree32()
	usedTweets, tips, held = bptree.NewBPTree32(), bptree.NewBPTree32(), bptree.NewBPTree32()
	nextTipID, totalTips, totalValue, linkCount, recent = 1, 0, 0, 0, nil
}

func at(ts int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(ts, 0)
	testing.SetContext(ctx)
}


func send(ugnot int64) {
	testing.SetOriginSend(chain.Coins{{"ugnot", ugnot}})
}

func noSend() { testing.SetOriginSend(nil) }

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

func setup(cur realm) {
	reset()
	at(fxNow)
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", 1_000_000_000}})
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	AddAttestor(cross(cur), fxKeyA, "test attestor")
}

func TestTipBeforeLinkThenClaimByLinking(cur realm, t *testing.T) {
	setup(cur)

	// Bob tips @alice, who is not on Gno.land yet.
	testing.SetRealm(testing.NewUserRealm(bob))
	send(2_000_000)
	id := Send(cross(cur), fxUIDAlice, "@Alice", fxNow-30, fxR1, "welcome to gno.land")
	uassert.Equal(t, uint64(1), id)
	n, total := Held(fxUIDAlice)
	uassert.Equal(t, 1, n)
	uassert.Equal(t, int64(2_000_000), total)
	uassert.True(t, strings.Contains(TipInfo(1), "|waiting|"))

	// Alice links with her proof tweet: the held tip is paid in the same tx.
	testing.SetRealm(testing.NewUserRealm(alice))
	noSend()
	before := balance(alice)
	res := Link(cross(cur), fxUIDAlice, "alice", fxT1, false, fxNow-20, fxL1)
	uassert.True(t, strings.Contains(res, "paid out 2 GNOT"), res)
	uassert.Equal(t, before+2_000_000, balance(alice))
	n, _ = Held(fxUIDAlice)
	uassert.Equal(t, 0, n)

	// Identity API.
	uassert.Equal(t, alice, Resolve("alice@x"))
	uassert.Equal(t, alice, AddressOf("@ALICE"))
	uassert.Equal(t, "alice@x", NameOf(alice))
	uassert.Equal(t, fxUIDAlice, UIDOf(alice))
	uassert.True(t, IsLinked(alice))
	uassert.False(t, IsLinked(bob))
	// @_gnoland's id was minted 2022-04-27: about 1686 days before fxNow.
	uassert.Equal(t, int64(1686), AccountAgeDays(alice))
	uassert.True(t, IsVerified(alice, 365))
	uassert.False(t, IsVerified(alice, 5000))
	uassert.False(t, IsVerified(bob, 0))

	// Linked now, so a tip by handle needs no attestation and is paid at once.
	testing.SetRealm(testing.NewUserRealm(bob))
	send(1_000_000)
	before = balance(alice)
	SendToHandle(cross(cur), "alice", "")
	uassert.Equal(t, before+1_000_000, balance(alice))
	uassert.True(t, strings.Contains(TipInfo(2), "|claimed|"))

	linked, count, value := Stats()
	uassert.Equal(t, 1, linked)
	uassert.Equal(t, int64(2), count)
	uassert.Equal(t, int64(3_000_000), value)
}

func TestAttestationChecks(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	send(1_000_000)

	// Signed by a key the realm does not trust.
	uassert.AbortsWithMessage(t, cur, "xid: not enough valid signatures from trusted attestors", func() {
		Send(cross(cur), fxUIDAlice, "alice", fxNow-30, fxR1B, "")
	})
	// A valid signature over different fields (handle changed).
	uassert.AbortsWithMessage(t, cur, "xid: not enough valid signatures from trusted attestors", func() {
		Send(cross(cur), fxUIDAlice, "alicia", fxNow-30, fxR1, "")
	})
	// Too old.
	at(fxNow + 3600)
	uassert.AbortsWithMessage(t, cur, ErrStale.Error(), func() {
		Send(cross(cur), fxUIDAlice, "alice", fxNow-30, fxR1, "")
	})
	// From the future.
	at(fxNow - 1000)
	uassert.AbortsWithMessage(t, cur, ErrFuture.Error(), func() {
		Send(cross(cur), fxUIDAlice, "alice", fxNow-30, fxR1, "")
	})
	at(fxNow)

	// Two-of-two: one signature is no longer enough.
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	noSend()
	AddAttestor(cross(cur), fxKeyB, "second attestor")
	SetThreshold(cross(cur), 2)
	testing.SetRealm(testing.NewUserRealm(bob))
	send(1_000_000)
	uassert.AbortsWithMessage(t, cur, "xid: not enough valid signatures from trusted attestors", func() {
		Send(cross(cur), fxUIDAlice, "alice", fxNow-30, fxR1, "")
	})
	Send(cross(cur), fxUIDAlice, "alice", fxNow-30, fxR1+","+fxR1B, "")

	// Only the admin manages attestors.
	noSend()
	uassert.AbortsWithMessage(t, cur, ErrNotAdmin.Error(), func() { AddAttestor(cross(cur), fxKeyB, "x") })
	uassert.AbortsWithMessage(t, cur, ErrNotAdmin.Error(), func() { SetThreshold(cross(cur), 1) })
}

func TestLinkChecks(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	noSend()

	// Proof tweet older than 24h, read from its id.
	uassert.AbortsWithMessage(t, cur, ErrOldTweet.Error(), func() {
		Link(cross(cur), fxUIDAlice, "alice", fxTOld, false, fxNow-20, fxL1)
	})
	// The signature names alice's address: bob cannot use it.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "xid: not enough valid signatures from trusted attestors", func() {
		Link(cross(cur), fxUIDAlice, "alice", fxT1, false, fxNow-20, fxL1)
	})
	// Badge flipped: signature no longer matches.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "xid: not enough valid signatures from trusted attestors", func() {
		Link(cross(cur), fxUIDAlice, "alice", fxT1, true, fxNow-20, fxL1)
	})
	Link(cross(cur), fxUIDAlice, "alice", fxT1, false, fxNow-20, fxL1)
	// The same proof tweet cannot be used twice.
	uassert.AbortsWithMessage(t, cur, ErrTweetUsed.Error(), func() {
		Link(cross(cur), fxUIDAlice, "alice", fxT1, false, fxNow-20, fxL1)
	})
}

func TestHijackedXAccountIsVetoed(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	noSend()
	Link(cross(cur), fxUIDAlice, "alice", fxT1, false, fxNow-20, fxL1)

	// Two hours later someone with control of @alice tries to point it at mallory.
	at(fxNow + 7200)
	testing.SetRealm(testing.NewUserRealm(mallory))
	res := Link(cross(cur), fxUIDAlice, "alice", fxT2, false, fxNow+7190, fxL2)
	uassert.True(t, strings.Contains(res, "move started"), res)
	uassert.Equal(t, alice, Resolve("alice"))
	to, _ := PendingMove(fxUIDAlice)
	uassert.Equal(t, mallory, to)

	// Tips during the move are held, not paid to anyone.
	testing.SetRealm(testing.NewUserRealm(bob))
	send(5_000_000)
	before := balance(alice)
	SendToHandle(cross(cur), "alice", "")
	uassert.Equal(t, before, balance(alice))
	n, _ := Held(fxUIDAlice)
	uassert.Equal(t, 1, n)

	// It cannot finish early, and only alice can veto.
	noSend()
	uassert.AbortsWithMessage(t, cur, ErrRelinkNotReady.Error(), func() { FinishMove(cross(cur), fxUIDAlice) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, ErrNotLinked.Error(), func() { VetoMove(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(alice))
	VetoMove(cross(cur))
	to, _ = PendingMove(fxUIDAlice)
	uassert.Equal(t, address(""), to)

	// Alice collects what was held.
	Claim(cross(cur))
	uassert.Equal(t, before+5_000_000, balance(alice))
}

func TestMoveFinishesAfterCooldown(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	noSend()
	Link(cross(cur), fxUIDAlice, "alice", fxT1, false, fxNow-20, fxL1)

	at(fxNow + 7200)
	testing.SetRealm(testing.NewUserRealm(mallory))
	Link(cross(cur), fxUIDAlice, "alice", fxT3, false, fxNow+7195, fxL3)

	at(fxNow + 7200 + RelinkCooldown + 1)
	testing.SetRealm(testing.NewUserRealm(carol)) // anyone may finish it
	FinishMove(cross(cur), fxUIDAlice)
	uassert.Equal(t, mallory, Resolve("alice@x"))
	uassert.False(t, IsLinked(alice))
	uassert.True(t, IsLinked(mallory))
}

func TestRefundAfterExpiry(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(carol))
	send(3_000_000)
	id := Send(cross(cur), fxUIDDave, "dave", fxNow-10, fxR2, "")
	noSend()

	uassert.AbortsWithMessage(t, cur, ErrNotRefundable.Error(), func() { Refund(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bob))
	at(fxNow + TipTTL + 1)
	uassert.AbortsWithMessage(t, cur, ErrNotSender.Error(), func() { Refund(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(carol))
	before := balance(carol)
	Refund(cross(cur), id)
	uassert.Equal(t, before+3_000_000, balance(carol))
	uassert.True(t, strings.Contains(TipInfo(id), "|refunded|"))
	n, _ := Held(fxUIDDave)
	uassert.Equal(t, 0, n)
	uassert.AbortsWithMessage(t, cur, ErrTipNotHeld.Error(), func() { Refund(cross(cur), id) })
}

func TestSendLimits(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	send(MinTip - 1)
	uassert.AbortsWithMessage(t, cur, ErrTipTooSmall.Error(), func() {
		Send(cross(cur), fxUIDAlice, "alice", fxNow-30, fxR1, "")
	})
	testing.SetOriginSend(chain.Coins{{"foo", 1_000_000}})
	uassert.AbortsWithMessage(t, cur, ErrOnlyUgnot.Error(), func() {
		Send(cross(cur), fxUIDAlice, "alice", fxNow-30, fxR1, "")
	})
	send(1_000_000)
	uassert.AbortsWithMessage(t, cur, ErrMemoTooLong.Error(), func() {
		Send(cross(cur), fxUIDAlice, "alice", fxNow-30, fxR1, strings.Repeat("x", 141))
	})
	uassert.AbortsWithMessage(t, cur, ErrHandleNotLinked.Error(), func() {
		SendToHandle(cross(cur), "nobody", "")
	})
}

func TestUnlink(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	noSend()
	Link(cross(cur), fxUIDAlice, "alice", fxT1, false, fxNow-20, fxL1)
	Unlink(cross(cur))
	uassert.False(t, IsLinked(alice))
	uassert.Equal(t, address(""), Resolve("alice"))
	uassert.AbortsWithMessage(t, cur, ErrNotLinked.Error(), func() { Unlink(cross(cur)) })
}

func TestRender(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	send(2_500_000)
	Send(cross(cur), fxUIDAlice, "alice", fxNow-30, fxR1, "gm [click](https://evil) <gno-frame>")
	testing.SetRealm(testing.NewUserRealm(alice))
	noSend()
	Link(cross(cur), fxUIDAlice, "alice", fxT1, false, fxNow-20, fxL1)

	home := Render("")
	uassert.True(t, strings.Contains(home, "[alice@x](:x/alice)"), home)
	uassert.True(t, strings.Contains(home, "2.5 GNOT"), home)

	p := Render("x/Alice")
	uassert.True(t, strings.Contains(p, "1686 days"), p)
	uassert.True(t, strings.Contains(p, "SendToHandle"), p)

	tip := Render("tip/1")
	uassert.True(t, strings.Contains(tip, "\\[click\\]\\(https://evil\\) &lt;gno-frame&gt;"), tip)
	uassert.True(t, strings.Contains(Render("x/nobody"), "has not linked"))
	uassert.True(t, strings.Contains(Render("attestors"), fxKeyA))
}

func TestFormatGNOT(t *testing.T) {
	uassert.Equal(t, "0.01 GNOT", formatGNOT(10_000))
	uassert.Equal(t, "1 GNOT", formatGNOT(1_000_000))
	uassert.Equal(t, "12.000001 GNOT", formatGNOT(12_000_001))
}

func TestJSON(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	send(2_000_000)
	Send(cross(cur), fxUIDAlice, "alice", fxNow-30, fxR1, "say \"hi\" <b>\n")

	a := AccountJSON(fxUIDAlice)
	uassert.Equal(t, `{"uid":"1519409240217198592","created_at":1651090366,"age_days":1686,"held_count":1,"held_total":2000000,"linked":false}`, a)
	uassert.Equal(t, `[{"id":1,"from":"`+bob.String()+`","uid":"1519409240217198592","handle":"alice","amount":2000000,"memo":"say \"hi\" \u003cb\u003e\u000a","status":"waiting","created_at":1796832000,"expires_at":1799424000}]`, HeldJSON(fxUIDAlice))

	testing.SetRealm(testing.NewUserRealm(alice))
	noSend()
	Link(cross(cur), fxUIDAlice, "alice", fxT1, false, fxNow-20, fxL1)
	h := HandleJSON("@Alice")
	uassert.True(t, strings.Contains(h, `"linked":true,"handle":"alice","address":"`+alice.String()+`"`), h)
	uassert.True(t, strings.Contains(h, `"received":2000000,"received_count":1`), h)
	uassert.Equal(t, `{"linked":false,"handle":"nobody"}`, HandleJSON("nobody"))
	uassert.Equal(t, "null", HandleJSON("bad-handle"))
	uassert.True(t, strings.Contains(TipsJSON(0, 10), `"status":"claimed","created_at":1796832000,"expires_at":1799424000,"paid_to":"`+alice.String()+`"`))
	uassert.True(t, strings.Contains(LinksJSON(), `"handle":"alice"`))
	uassert.Equal(t, `{"linked":1,"tips":1,"volume":2000000,"attestors":1,"threshold":1}`, StatsJSON())
	uassert.Equal(t, "[]", HeldJSON(fxUIDAlice))

	testing.SetRealm(testing.NewUserRealm(bob))
	send(1_000_000)
	uassert.AbortsWithMessage(t, cur, ErrBadMemo.Error(), func() { SendToHandle(cross(cur), "alice", "\xff") })
}
