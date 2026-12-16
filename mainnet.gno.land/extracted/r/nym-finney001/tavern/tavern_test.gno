package tavern

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"

	"gno.land/r/nym-finney001/day100"
)

var ownerAddr = address("g1z98djfjxyccp6hnlhehuprqq4xwtjkrlwqnkz0")

// testing.SetRealm only lasts for the function that calls it, so every
// test sets the calling wallet inline, right before the call it is for.

// claimBadge gives addr a Day 100 badge through the real Day 100 realm.
func claimBadge(cur realm, t *testing.T, addr address) {
	testing.SetRealm(testing.NewUserRealm(addr))
	testing.SetOriginCaller(addr)
	urequire.NotPanics(t, cur, func() {
		day100.Claim(cross(cur), "")
	})
}

func TestSign_NeedsBadge(cur realm, t *testing.T) {
	nobadge := testutils.TestAddress("nobadge")
	testing.SetRealm(testing.NewUserRealm(nobadge))
	testing.SetOriginCaller(nobadge)
	uassert.AbortsWithMessage(t, cur, ErrNoBadge.Error(), func() {
		Sign(cross(cur), "hello")
	})
	uassert.False(t, HasSigned(nobadge))
}

func TestSign_WithBadge(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	claimBadge(cur, t, alice)
	before := Count()

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	urequire.NotPanics(t, cur, func() {
		Sign(cross(cur), "  first 100 days,\n\nwhat a ride  ")
	})

	uassert.Equal(t, before+1, Count())
	e, ok := EntryOf(alice)
	uassert.True(t, ok)
	serial, _, _ := day100.BadgeOf(alice)
	uassert.Equal(t, serial, e.Serial)
	uassert.Equal(t, "first 100 days, what a ride", e.Message) // spaces and line breaks folded
	uassert.False(t, e.Edited)
}

func TestSign_Rewrite(cur realm, t *testing.T) {
	bob := testutils.TestAddress("bob")
	claimBadge(cur, t, bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	urequire.NotPanics(t, cur, func() { Sign(cross(cur), "v1") })
	count := Count()

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	urequire.NotPanics(t, cur, func() { Sign(cross(cur), "v2") })
	uassert.Equal(t, count, Count()) // still one entry per holder
	e, _ := EntryOf(bob)
	uassert.Equal(t, "v2", e.Message)
	uassert.True(t, e.Edited)
}

func TestSign_BadMessages(cur realm, t *testing.T) {
	carol := testutils.TestAddress("carol")
	claimBadge(cur, t, carol)

	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	uassert.AbortsWithMessage(t, cur, ErrEmpty.Error(), func() { Sign(cross(cur), "   \n ") })
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	uassert.AbortsWithMessage(t, cur, ErrTooLong.Error(), func() { Sign(cross(cur), strings.Repeat("a", MaxMessage+1)) })
	// The limit counts characters, not bytes: 280 emoji are fine.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	urequire.NotPanics(t, cur, func() { Sign(cross(cur), strings.Repeat("🍺", MaxMessage)) })
}

func TestSign_NotFromWallet(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/proxy"))
	uassert.AbortsWithMessage(t, cur, ErrNonUserCall.Error(), func() {
		Sign(cross(cur), "hi")
	})
}

func TestHide(cur realm, t *testing.T) {
	troll := testutils.TestAddress("troll")
	claimBadge(cur, t, troll)
	testing.SetRealm(testing.NewUserRealm(troll))
	testing.SetOriginCaller(troll)
	urequire.NotPanics(t, cur, func() { Sign(cross(cur), "spam spam spam") })

	stranger := testutils.TestAddress("stranger")
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	uassert.AbortsWithMessage(t, cur, "ownable: caller is not owner", func() {
		Hide(cross(cur), troll, true)
	})

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginCaller(ownerAddr)
	urequire.NotPanics(t, cur, func() { Hide(cross(cur), troll, true) })
	e, _ := EntryOf(troll)
	uassert.True(t, e.Hidden)
	page := Render("")
	uassert.True(t, strings.Contains(page, "Hidden by the owner"))
	uassert.False(t, strings.Contains(page, "spam spam spam"))

	// A hidden message can't be rewritten back into view.
	testing.SetRealm(testing.NewUserRealm(troll))
	testing.SetOriginCaller(troll)
	uassert.AbortsWithMessage(t, cur, ErrHidden.Error(), func() { Sign(cross(cur), "sneaky") })

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginCaller(ownerAddr)
	uassert.AbortsWithMessage(t, cur, ErrNotFound.Error(), func() {
		Hide(cross(cur), testutils.TestAddress("ghost"), true)
	})
}

func TestNewest_Order(cur realm, t *testing.T) {
	d := testutils.TestAddress("dave")
	e := testutils.TestAddress("erin")
	claimBadge(cur, t, d)
	claimBadge(cur, t, e)
	testing.SetRealm(testing.NewUserRealm(d))
	testing.SetOriginCaller(d)
	urequire.NotPanics(t, cur, func() { Sign(cross(cur), "dave was here") })
	testing.SetRealm(testing.NewUserRealm(e))
	testing.SetOriginCaller(e)
	urequire.NotPanics(t, cur, func() { Sign(cross(cur), "erin was here") })

	top := Newest(0, 2)
	uassert.Equal(t, 2, len(top))
	uassert.Equal(t, e, top[0].Addr)
	uassert.Equal(t, d, top[1].Addr)
	uassert.Equal(t, 0, len(Newest(0, 0)))
	uassert.Equal(t, 0, len(Newest(-1, 5)))
}

func TestRender(cur realm, t *testing.T) {
	m := testutils.TestAddress("mallory")
	claimBadge(cur, t, m)
	testing.SetRealm(testing.NewUserRealm(m))
	testing.SetOriginCaller(m)
	urequire.NotPanics(t, cur, func() { Sign(cross(cur), "[click me](https://evil.example) # big") })

	page := Render("")
	uassert.True(t, strings.Contains(page, "# The Day 100 Tavern"))
	uassert.True(t, strings.Contains(page, "Sign the guestbook"))
	// The message shows as text, never as a live link or heading.
	uassert.True(t, strings.Contains(page, `\[click me\]\(https://evil\.example\) \# big`))
	uassert.False(t, strings.Contains(page, "[click me](https://evil.example)"))
	uassert.True(t, strings.Contains(Render("nope"), "Page not found"))
	// Founding holders are marked, through a second call into Day 100.
	uassert.Equal(t, day100.IsFounding(m), strings.Contains(page, "Founding holder"))
}

func TestSign_RefusesCoins(cur realm, t *testing.T) {
	payer := testutils.TestAddress("tavernpayer")
	claimBadge(cur, t, payer)
	testing.SetRealm(testing.NewUserRealm(payer))
	testing.SetOriginCaller(payer)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	uassert.AbortsWithMessage(t, cur, ErrCoinsSent.Error(), func() {
		Sign(cross(cur), "hello")
	})
	testing.SetOriginSend(chain.Coins{})
	uassert.False(t, HasSigned(payer))
}

func TestEscape(t *testing.T) {
	uassert.Equal(t, `\*bold\* \_x\_ \<b\> \!\[img\]`, escape("*bold* _x_ <b> ![img]"))
	uassert.Equal(t, "plain words 123", escape("plain words 123"))
}
