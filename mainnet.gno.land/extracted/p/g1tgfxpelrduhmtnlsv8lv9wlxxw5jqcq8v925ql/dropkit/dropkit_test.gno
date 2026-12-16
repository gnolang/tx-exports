package dropkit

import (
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	t0    = time.Date(2026, 12, 12, 10, 0, 0, 0, time.UTC)
)

func TestIsHex32(t *testing.T) {
	uassert.True(t, IsHex32(HashHex("x")))
	uassert.False(t, IsHex32(""))
	uassert.False(t, IsHex32("ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef0123456789"))
	uassert.False(t, IsHex32("zz"+HashHex("x")[2:]))
	uassert.False(t, IsHex32(HashHex("x")+"0"))
}

func TestIsHandle(t *testing.T) {
	for _, ok := range []string{"abc", "lagos-desk", "desk_2", "a234567890123456789012x4"} {
		uassert.True(t, IsHandle(ok), ok)
	}
	for _, bad := range []string{"", "ab", "1desk", "Desk", "desk!", "desk space", "a2345678901234567890123x45"} {
		uassert.False(t, IsHandle(bad), bad)
	}
}

func TestIsBoxPubKey(t *testing.T) {
	uassert.True(t, IsBoxPubKey("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="))
	uassert.True(t, IsBoxPubKey("9w2ePn3jH8m0Yq0pQ1X3Yb7n2kJr3vH3k0Ksv5mQ0E4="))
	uassert.False(t, IsBoxPubKey("AAAA"))
	uassert.False(t, IsBoxPubKey("!!!!AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="))
	uassert.False(t, IsBoxPubKey("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="))
}

func TestIsLink(t *testing.T) {
	uassert.True(t, IsLink("ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi"))
	uassert.True(t, IsLink("https://files.example.org/leak.bin"))
	uassert.True(t, IsLink("ar://abc"))
	uassert.False(t, IsLink(""))
	uassert.False(t, IsLink("http://insecure.example"))
	uassert.False(t, IsLink("javascript:alert(1)"))
	uassert.False(t, IsLink("https://x.y/a b"))
	uassert.False(t, IsLink("https://x.y/a)[click](evil"))
	long := "https://"
	for len(long) <= MaxLinkLen {
		long += "a"
	}
	uassert.False(t, IsLink(long))
}

func TestCleanText(t *testing.T) {
	s, ok := CleanText("  Hello | <b>world</b>\n# `x` [y](z) ", 100)
	uassert.True(t, ok)
	uassert.Equal(t, "Hello / (b)world(/b)  'x' (y)(z)", s)
	_, ok = CleanText("toolong", 3)
	uassert.False(t, ok)
}

func TestCommitment(t *testing.T) {
	secret := "0123456789abcdef0123456789abcdef"
	c := Commitment(secret, alice)
	uassert.True(t, IsHex32(c))
	// Known-answer test so the JS helper page and the realm agree.
	uassert.Equal(t, HashHex("sealeddrop/v1|"+secret+"|"+alice.String()), c)
	uassert.True(t, CheckReveal(c, secret, alice))
	uassert.False(t, CheckReveal(c, secret, bob), "payout address is bound")
	uassert.False(t, CheckReveal(c, secret+"x", alice))
	uassert.False(t, CheckReveal(c, "short", alice), "too short secret")
	uassert.False(t, CheckReveal("nothex", secret, alice))
}

func TestEscrowAwardAndPay(t *testing.T) {
	_, err := NewEscrow(alice, 0, t0.Add(time.Hour), t0)
	uassert.ErrorIs(t, err, ErrBadAmount)
	_, err = NewEscrow(alice, 5, t0, t0)
	uassert.ErrorIs(t, err, ErrBadDeadline)

	e, err := NewEscrow(alice, 1000, t0.Add(24*time.Hour), t0)
	uassert.NoError(t, err)
	uassert.Equal(t, "open", e.State.String())
	uassert.True(t, e.AcceptsDrops(t0))
	uassert.False(t, e.AcceptsDrops(t0.Add(25*time.Hour)))

	uassert.ErrorIs(t, e.Pay(), ErrNotAwarded)
	uassert.ErrorIs(t, e.Award(bob, "1", t0), ErrNotFunder)
	uassert.NoError(t, e.Award(alice, "7", t0.Add(30*time.Hour)), "award inside grace window")
	uassert.Equal(t, "7", e.Winner)
	uassert.Equal(t, "awarded", e.State.String())
	uassert.ErrorIs(t, e.Award(alice, "8", t0), ErrNotOpen)
	uassert.ErrorIs(t, e.Refund(alice, t0.Add(1000*time.Hour)), ErrNotOpen)
	uassert.NoError(t, e.Pay())
	uassert.Equal(t, "paid", e.State.String())
	uassert.ErrorIs(t, e.Pay(), ErrNotAwarded, "no double pay")
}

func TestEscrowRefund(t *testing.T) {
	e, _ := NewEscrow(alice, 1000, t0.Add(24*time.Hour), t0)
	uassert.ErrorIs(t, e.Refund(alice, t0.Add(25*time.Hour)), ErrNotExpired, "grace window still open")
	late := t0.Add(24*time.Hour + AwardGrace + time.Second)
	uassert.ErrorIs(t, e.Refund(bob, late), ErrNotFunder)
	uassert.ErrorIs(t, e.Award(alice, "1", late), ErrExpired)
	uassert.NoError(t, e.Refund(alice, late))
	uassert.Equal(t, "refunded", e.State.String())
	uassert.ErrorIs(t, e.Refund(alice, late), ErrNotOpen)
	uassert.Equal(t, "unknown", EscrowState(42).String())
}

func TestReceipt(t *testing.T) {
	r := Receipt{
		DropID:      3,
		Desk:        "lagos-desk",
		ContentHash: HashHex("cipher"),
		Link:        "ipfs://bafy",
		Commitment:  HashHex("c"),
		Height:      42,
		Time:        t0,
	}
	want := "sealeddrop-receipt/v1|3|lagos-desk|" + HashHex("cipher") + "|ipfs://bafy|" + HashHex("c") + "|42|2026-12-12T10:00:00Z"
	uassert.Equal(t, want, r.Canonical())
	uassert.Equal(t, HashHex(want), r.Fingerprint())
	md := r.Markdown()
	uassert.True(t, len(md) > 0)
	r2 := r
	r2.Link = "ipfs://other"
	uassert.NotEqual(t, r.Fingerprint(), r2.Fingerprint(), "any field change changes the fingerprint")
}
