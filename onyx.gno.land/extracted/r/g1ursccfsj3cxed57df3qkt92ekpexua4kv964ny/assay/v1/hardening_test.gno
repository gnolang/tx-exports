package assay

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestUpperCaseSubjectRejected(cur realm, t *testing.T) {
	reset()
	issuer := testutils.TestAddress("issuer")
	subject := testutils.TestAddress("subject")

	testing.SetRealm(testing.NewUserRealm(issuer))
	RegisterSchema(cross(cur), "kyc-basic", "Basic identity check")

	upper := address(strings.ToUpper(string(subject)))
	uassert.AbortsContains(t, cur, "lower case", func() {
		Attest(cross(cur), upper, "kyc-basic", "", 0)
	})
	_, attCount := Stats()
	uassert.Equal(t, 0, attCount)
}

func TestDescriptionMustBePlainText(cur realm, t *testing.T) {
	reset()
	creator := testutils.TestAddress("creator")
	testing.SetRealm(testing.NewUserRealm(creator))

	for _, bad := range []string{
		"[click here](https://example.com)",
		"two\nlines",
		"<b>bold</b>",
		"use `code`",
	} {
		uassert.AbortsContains(t, cur, "plain text", func() {
			RegisterSchema(cross(cur), "spam", bad)
		})
	}
	uassert.NotAborts(t, cur, func() {
		RegisterSchema(cross(cur), "fine", "A plain description, with punctuation (ok).")
	})
}

func TestRevokeAndReplaceEdges(cur realm, t *testing.T) {
	reset()
	a := testutils.TestAddress("issuerA")
	b := testutils.TestAddress("issuerB")
	subject := testutils.TestAddress("subject")

	testing.SetRealm(testing.NewUserRealm(a))
	RegisterSchema(cross(cur), "kyc-basic", "Basic identity check")
	Attest(cross(cur), subject, "kyc-basic", "from a", 0)
	testing.SetRealm(testing.NewUserRealm(b))
	Attest(cross(cur), subject, "kyc-basic", "from b", 0)

	_, attCount := Stats()
	uassert.Equal(t, 2, attCount)

	testing.SetRealm(testing.NewUserRealm(a))
	Revoke(cross(cur), subject, "kyc-basic")
	uassert.False(t, IsValidFrom(subject, "kyc-basic", a))
	uassert.True(t, IsValidFrom(subject, "kyc-basic", b))

	Attest(cross(cur), subject, "kyc-basic", "from a again", 0)
	uassert.True(t, IsValidFrom(subject, "kyc-basic", a))
	_, attCount = Stats()
	uassert.Equal(t, 2, attCount)
	got, _ := Get(subject, "kyc-basic", a)
	uassert.False(t, got.Revoked)

	uassert.AbortsContains(t, cur, "no such attestation", func() {
		Revoke(cross(cur), subject, "kyc-basic|"+b.String())
	})
	uassert.True(t, IsValidFrom(subject, "kyc-basic", b))
}
