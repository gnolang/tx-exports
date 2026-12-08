package cosign

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	mal   = testutils.TestAddress("mallory")

	digest = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
	t0     = time.Date(2026, 12, 8, 12, 0, 0, 0, time.UTC)
)

func newDoc(t *testing.T, deadline time.Time) *Document {
	d, err := New(1, digest, "Lease, unit 4B", "12 months", alice, []address{bob, carol}, t0, 10, deadline)
	urequire.NoError(t, err)
	return d
}

func TestNormalizeDigest(t *testing.T) {
	got, err := NormalizeDigest("  SHA256:" + strings.ToUpper(digest) + " ")
	urequire.NoError(t, err)
	uassert.Equal(t, digest, got)

	for _, bad := range []string{"", "abc", digest + "0", digest[:63] + "g", "sha1:" + digest} {
		_, err := NormalizeDigest(bad)
		uassert.ErrorIs(t, err, ErrBadDigest, bad)
	}
}

func TestParseSigners(t *testing.T) {
	list, err := ParseSigners(bob.String() + ", " + carol.String() + "\n" + bob.String())
	urequire.NoError(t, err)
	uassert.Equal(t, 2, len(list))
	uassert.Equal(t, bob, list[0])
	uassert.Equal(t, carol, list[1])

	_, err = ParseSigners("  , ")
	uassert.ErrorIs(t, err, ErrNoSigners)
	_, err = ParseSigners("g1notanaddress")
	uassert.ErrorIs(t, err, ErrBadAddress)

	many := []string{}
	for i := 0; i <= MaxSigners; i++ {
		many = append(many, testutils.TestAddress("s"+strings.Repeat("x", i)).String())
	}
	_, err = ParseSigners(strings.Join(many, ","))
	uassert.ErrorIs(t, err, ErrTooManySigners)
}

func TestNewValidation(t *testing.T) {
	_, err := New(1, digest, "  ", "", alice, []address{bob}, t0, 1, time.Time{})
	uassert.ErrorIs(t, err, ErrEmptyTitle)
	_, err = New(1, digest, strings.Repeat("a", MaxTitleLen+1), "", alice, []address{bob}, t0, 1, time.Time{})
	uassert.ErrorIs(t, err, ErrTitleTooLong)
	_, err = New(1, digest, "ok", strings.Repeat("a", MaxNoteLen+1), alice, []address{bob}, t0, 1, time.Time{})
	uassert.ErrorIs(t, err, ErrNoteTooLong)
	_, err = New(1, "nope", "ok", "", alice, []address{bob}, t0, 1, time.Time{})
	uassert.ErrorIs(t, err, ErrBadDigest)
	_, err = New(1, digest, "ok", "", alice, nil, t0, 1, time.Time{})
	uassert.ErrorIs(t, err, ErrNoSigners)

	d := newDoc(t, time.Time{})
	uassert.Equal(t, alice, d.Owner)
	uassert.Equal(t, Collecting.String(), d.StatusAt(t0).String())
	uassert.Equal(t, 1, len(d.Trail))
	uassert.Equal(t, 2, len(d.Pending()))
}

func TestSignToComplete(t *testing.T) {
	d := newDoc(t, time.Time{})
	t1 := t0.Add(time.Hour)
	uassert.ErrorIs(t, d.Sign(mal, digest, t1, 11), ErrNotSigner)
	uassert.ErrorIs(t, d.Sign(bob, strings.Repeat("0", 64), t1, 11), ErrDigestMismatch)
	uassert.ErrorIs(t, d.Sign(bob, "zz", t1, 11), ErrBadDigest)

	urequire.NoError(t, d.Sign(bob, "sha256:"+strings.ToUpper(digest), t1, 11))
	uassert.ErrorIs(t, d.Sign(bob, digest, t1, 11), ErrAlreadyAnswered)
	uassert.Equal(t, Collecting.String(), d.StatusAt(t1).String())
	uassert.Equal(t, 1, d.SignedCount())
	uassert.True(t, d.CompletedAt().IsZero())

	t2 := t1.Add(time.Hour)
	urequire.NoError(t, d.Sign(carol, digest, t2, 12))
	uassert.Equal(t, Complete.String(), d.StatusAt(t2).String())
	uassert.True(t, t2.Equal(d.CompletedAt()))
	uassert.Equal(t, 0, len(d.Pending()))
	// registered, signed, signed, completed
	uassert.Equal(t, 4, len(d.Trail))
	uassert.Equal(t, "completed", d.Trail[3].Action)

	// a complete document stays complete after any deadline
	uassert.Equal(t, Complete.String(), d.StatusAt(t2.Add(1000*time.Hour)).String())
}

func TestDecline(t *testing.T) {
	d := newDoc(t, time.Time{})
	uassert.ErrorIs(t, d.Decline(bob, strings.Repeat("r", MaxReasonLen+1), t0, 11), ErrReasonTooLong)
	urequire.NoError(t, d.Decline(bob, "wrong rent amount", t0, 11))
	uassert.Equal(t, Declined.String(), d.StatusAt(t0).String())
	uassert.Equal(t, "wrong rent amount", d.AnswerOf(bob).Reason)
	uassert.ErrorIs(t, d.Sign(carol, digest, t0, 12), ErrNotOpen)
	uassert.ErrorIs(t, d.Decline(carol, "", t0, 12), ErrNotOpen)
}

func TestDeadline(t *testing.T) {
	d := newDoc(t, t0.Add(48*time.Hour))
	urequire.NoError(t, d.Sign(bob, digest, t0.Add(time.Hour), 11))
	late := t0.Add(49 * time.Hour)
	uassert.Equal(t, Expired.String(), d.StatusAt(late).String())
	uassert.ErrorIs(t, d.Sign(carol, digest, late, 99), ErrNotOpen)
	uassert.Equal(t, Collecting.String(), d.StatusAt(t0.Add(47*time.Hour)).String())
}

func TestRevokeAndTransfer(t *testing.T) {
	d := newDoc(t, time.Time{})
	uassert.ErrorIs(t, d.Revoke(bob, "", t0, 11), ErrNotOwner)
	uassert.ErrorIs(t, d.Transfer(bob, carol, t0, 11), ErrNotOwner)
	uassert.ErrorIs(t, d.Transfer(alice, alice, t0, 11), ErrSameOwner)
	uassert.ErrorIs(t, d.Transfer(alice, address("bad"), t0, 11), ErrBadOwner)

	urequire.NoError(t, d.Transfer(alice, carol, t0, 11))
	uassert.Equal(t, carol, d.Owner)
	uassert.Equal(t, alice, d.Creator)
	uassert.ErrorIs(t, d.Revoke(alice, "", t0, 12), ErrNotOwner)

	urequire.NoError(t, d.Revoke(carol, "superseded by v2", t0, 12))
	uassert.Equal(t, Revoked.String(), d.StatusAt(t0).String())
	uassert.ErrorIs(t, d.Revoke(carol, "", t0, 13), ErrAlreadyRevoked)
	uassert.ErrorIs(t, d.Sign(bob, digest, t0, 13), ErrNotOpen)
	uassert.Equal(t, "revoked", d.Trail[len(d.Trail)-1].Action)
}

func TestStatusStrings(t *testing.T) {
	uassert.Equal(t, "Fully signed", Complete.String())
	uassert.Equal(t, "🟡 Collecting", Collecting.Badge())
	uassert.Equal(t, "9f86d0…0a08", Short(digest))
}
