package netting

// Independent pre-deploy review of v2 (2026-12-04). These tests PASS: each
// one pins a behaviour the reviewer found, none of which is a blocker.
// They document what v2's W3D-1 fix does NOT cover (per-set refusals fed
// by coinless declared values) and the reach of the W3D-3 fix.

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Close cannot be refused by declared values: s.grossValue (checked in
// Declare) bounds every per-set sum Close computes, and grossOut bounds a
// member's net below at -MaxInt64, so MinInt64 never reaches checkedAdd.
// Fill a set to exactly the gross cap with two unrelated debtors; Close
// must succeed, and the lifetime counters saturate rather than refuse.
func TestReview_CloseSucceedsAtTheSetGrossCap(cur realm, t *testing.T) {
	begin()
	savedGross, savedNet := lifetimeGrossValue, lifetimeNetValue
	conv := testutils.TestAddress("rv1conv")
	a := testutils.TestAddress("rv1a")
	b := testutils.TestAddress("rv1b")
	c := testutils.TestAddress("rv1c")
	d := testutils.TestAddress("rv1d")

	id := openAs(cur, conv, "at the cap")
	admitAs(cur, conv, id, a)
	admitAs(cur, conv, id, b)
	admitAs(cur, conv, id, c)
	admitAs(cur, conv, id, d)
	declareAs(cur, a, id, b, auditMaxInt64-1000)
	declareAs(cur, c, id, d, 1000)
	// a cannot push its own net to MinInt64: grossOut refuses first.
	testing.SetRealm(testing.NewUserRealm(a))
	uassert.AbortsWithMessage(t, cur, "gross outgoing would overflow", func() {
		Declare(cross(cur), id, c, 1001)
	})

	testing.SkipHeights(MinDeclareBlocks)
	testing.SetRealm(testing.NewUserRealm(b))
	uassert.NotAborts(t, cur, func() { Close(cross(cur), id) })
	uassert.Equal(t, stateSettling, Status(id))
	_, _, gv, nv := Compression(id)
	uassert.Equal(t, auditMaxInt64, gv)
	uassert.Equal(t, auditMaxInt64, nv)
	lifetimeGrossValue, lifetimeNetValue = savedGross, savedNet
}

// One admitted member pins an honest creditor's net and the set's gross at
// MaxInt64; afterwards no other member can declare toward that creditor,
// and nobody can declare anything in the set. Per-set, coinless.
func TestReview_OneMemberFreezesHonestDeclarations(cur realm, t *testing.T) {
	begin()
	conv := testutils.TestAddress("rv2conv")
	a := testutils.TestAddress("rv2a")
	b := testutils.TestAddress("rv2b")
	c := testutils.TestAddress("rv2c")

	id := openAs(cur, conv, "frozen")
	admitAs(cur, conv, id, a)
	admitAs(cur, conv, id, b)
	admitAs(cur, conv, id, c)
	declareAs(cur, a, id, c, auditMaxInt64)

	testing.SetRealm(testing.NewUserRealm(b))
	uassert.AbortsWithMessage(t, cur, "creditor net position would overflow", func() {
		Declare(cross(cur), id, c, 1000)
	})
	testing.SetRealm(testing.NewUserRealm(c))
	uassert.AbortsWithMessage(t, cur, "set gross value would overflow", func() {
		Declare(cross(cur), id, b, 1000)
	})
}

// W3D-3 is necessarily a special case: another realm's address (here v1's,
// which can never call v2's Withdraw) is still admissible.
func TestReview_OtherCodeAddressesStillAdmissible(cur realm, t *testing.T) {
	begin()
	conv := testutils.TestAddress("rv3conv")
	v1 := chain.PackageAddress("gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/netting")
	id := openAs(cur, conv, "foreign realm member")
	testing.SetRealm(testing.NewUserRealm(conv))
	uassert.NotAborts(t, cur, func() { Admit(cross(cur), id, v1) })
	uassert.True(t, IsMember(id, v1))
}

// Render error page: a path carrying markdown cannot inject a link.
func TestReview_RenderPathCannotInjectLink(t *testing.T) {
	out := Render("x`[pwn](https://evil.example)")
	uassert.False(t, contains(out, "[pwn](https"), out)
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
