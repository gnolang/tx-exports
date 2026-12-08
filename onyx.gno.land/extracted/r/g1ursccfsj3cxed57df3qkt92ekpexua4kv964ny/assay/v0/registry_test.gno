package assay

import (
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

// reset empties the registry between tests.
func reset() {
	schemas = avl.NewTree()
	claims = avl.NewTree()
}

func TestAttestAndCheck(cur realm, t *testing.T) {
	reset()
	issuer := testutils.TestAddress("issuer")
	subject := testutils.TestAddress("subject")
	other := testutils.TestAddress("other")

	testing.SetRealm(testing.NewUserRealm(issuer))
	RegisterSchema(cross(cur), "kyc-basic", "Basic identity check")
	Attest(cross(cur), subject, "kyc-basic", "level=1", 0)

	uassert.True(t, HasValid(subject, "kyc-basic", []address{issuer}))
	uassert.True(t, IsValidFrom(subject, "kyc-basic", issuer))
	uassert.False(t, HasValid(subject, "kyc-basic", []address{other}), "untrusted issuer must not count")
	uassert.False(t, HasValid(subject, "other-schema", []address{issuer}), "wrong schema must not count")
	uassert.False(t, HasValid(other, "kyc-basic", []address{issuer}), "other subject must not count")

	got, ok := Get(subject, "kyc-basic", issuer)
	urequire.True(t, ok)
	uassert.Equal(t, "level=1", got.Data)
	uassert.True(t, got.Issuer == issuer)
	uassert.True(t, got.Subject == subject)
	uassert.False(t, got.Revoked)

	schemaCount, attCount := Stats()
	uassert.Equal(t, 1, schemaCount)
	uassert.Equal(t, 1, attCount)
}

func TestAnyTrustedIssuerIsEnough(cur realm, t *testing.T) {
	reset()
	a := testutils.TestAddress("issuerA")
	b := testutils.TestAddress("issuerB")
	subject := testutils.TestAddress("subject")

	testing.SetRealm(testing.NewUserRealm(a))
	RegisterSchema(cross(cur), "member", "Is a member")
	testing.SetRealm(testing.NewUserRealm(b))
	Attest(cross(cur), subject, "member", "", 0)

	uassert.True(t, HasValid(subject, "member", []address{a, b}))
	uassert.False(t, HasValid(subject, "member", []address{a}))
}

func TestReplaceKeepsOneRecord(cur realm, t *testing.T) {
	reset()
	issuer := testutils.TestAddress("issuer")
	subject := testutils.TestAddress("subject")

	testing.SetRealm(testing.NewUserRealm(issuer))
	RegisterSchema(cross(cur), "score", "A score")
	Attest(cross(cur), subject, "score", "v=1", 0)
	Attest(cross(cur), subject, "score", "v=2", 0)

	_, attCount := Stats()
	uassert.Equal(t, 1, attCount, "re-attesting must replace, not add")
	got, _ := Get(subject, "score", issuer)
	uassert.Equal(t, "v=2", got.Data)
}

func TestRevoke(cur realm, t *testing.T) {
	reset()
	issuer := testutils.TestAddress("issuer")
	attacker := testutils.TestAddress("attacker")
	subject := testutils.TestAddress("subject")

	testing.SetRealm(testing.NewUserRealm(issuer))
	RegisterSchema(cross(cur), "kyc-basic", "Basic identity check")
	Attest(cross(cur), subject, "kyc-basic", "", 0)
	uassert.True(t, IsValidFrom(subject, "kyc-basic", issuer))

	// Someone else cannot revoke the issuer's claim.
	testing.SetRealm(testing.NewUserRealm(attacker))
	uassert.AbortsContains(t, cur, "no such attestation", func() {
		Revoke(cross(cur), subject, "kyc-basic")
	})
	uassert.True(t, IsValidFrom(subject, "kyc-basic", issuer))

	// The issuer can.
	testing.SetRealm(testing.NewUserRealm(issuer))
	Revoke(cross(cur), subject, "kyc-basic")
	uassert.False(t, IsValidFrom(subject, "kyc-basic", issuer))
	got, ok := Get(subject, "kyc-basic", issuer)
	urequire.True(t, ok)
	uassert.True(t, got.Revoked)

	// Revoking twice is harmless.
	uassert.NotAborts(t, cur, func() {
		Revoke(cross(cur), subject, "kyc-basic")
	})
}

func TestExpiry(cur realm, t *testing.T) {
	reset()
	issuer := testutils.TestAddress("issuer")
	subject := testutils.TestAddress("subject")

	testing.SetRealm(testing.NewUserRealm(issuer))
	RegisterSchema(cross(cur), "temp", "Temporary claim")

	uassert.AbortsContains(t, cur, "expiry must be in the future", func() {
		Attest(cross(cur), subject, "temp", "", 1)
	})

	future := time.Now().Unix() + 3600
	Attest(cross(cur), subject, "temp", "", future)
	uassert.True(t, IsValidFrom(subject, "temp", issuer))
}

func TestRejectedInputs(cur realm, t *testing.T) {
	reset()
	issuer := testutils.TestAddress("issuer")
	subject := testutils.TestAddress("subject")

	testing.SetRealm(testing.NewUserRealm(issuer))
	RegisterSchema(cross(cur), "kyc-basic", "Basic identity check")

	uassert.AbortsContains(t, cur, "self-attestation", func() {
		Attest(cross(cur), issuer, "kyc-basic", "", 0)
	})
	uassert.AbortsContains(t, cur, "unknown schema", func() {
		Attest(cross(cur), subject, "nope", "", 0)
	})
	uassert.AbortsContains(t, cur, "invalid subject", func() {
		Attest(cross(cur), address(""), "kyc-basic", "", 0)
	})
	uassert.AbortsContains(t, cur, "schema already exists", func() {
		RegisterSchema(cross(cur), "kyc-basic", "Again")
	})
	uassert.AbortsContains(t, cur, "schema name", func() {
		RegisterSchema(cross(cur), "Bad Name", "x")
	})

	long := ""
	for i := 0; i < 300; i++ {
		long += "x"
	}
	uassert.AbortsContains(t, cur, "data too long", func() {
		Attest(cross(cur), subject, "kyc-basic", long, 0)
	})
}

func TestRequire(cur realm, t *testing.T) {
	reset()
	issuer := testutils.TestAddress("issuer")
	subject := testutils.TestAddress("subject")

	testing.SetRealm(testing.NewUserRealm(issuer))
	RegisterSchema(cross(cur), "kyc-basic", "Basic identity check")

	uassert.PanicsContains(t, cur, "no valid 'kyc-basic' attestation", func() {
		Require(subject, "kyc-basic", []address{issuer})
	})

	Attest(cross(cur), subject, "kyc-basic", "", 0)
	uassert.NotPanics(t, cur, func() {
		Require(subject, "kyc-basic", []address{issuer})
	})
}

func TestTooManyTrusted(cur realm, t *testing.T) {
	reset()
	subject := testutils.TestAddress("subject")

	many := []address{}
	for i := 0; i < 11; i++ {
		many = append(many, testutils.TestAddress("issuer"+string(rune('a'+i))))
	}
	uassert.PanicsContains(t, cur, "too many trusted issuers", func() {
		HasValid(subject, "kyc-basic", many)
	})
}

func TestBySubjectPagination(cur realm, t *testing.T) {
	reset()
	subject := testutils.TestAddress("subject")
	otherSubject := testutils.TestAddress("subject2")
	a := testutils.TestAddress("issuerA")
	b := testutils.TestAddress("issuerB")
	c := testutils.TestAddress("issuerC")

	testing.SetRealm(testing.NewUserRealm(a))
	RegisterSchema(cross(cur), "member", "Is a member")
	for _, issuer := range []address{a, b, c} {
		testing.SetRealm(testing.NewUserRealm(issuer))
		Attest(cross(cur), subject, "member", "", 0)
	}
	testing.SetRealm(testing.NewUserRealm(a))
	Attest(cross(cur), otherSubject, "member", "", 0)

	all := BySubject(subject, 0, 50)
	uassert.Equal(t, 3, len(all))
	for _, att := range all {
		uassert.True(t, att.Subject == subject, "must only list claims about the requested subject")
	}

	uassert.Equal(t, 2, len(BySubject(subject, 0, 2)))
	uassert.Equal(t, 1, len(BySubject(subject, 2, 2)))
	uassert.Equal(t, 0, len(BySubject(subject, 3, 2)))
	uassert.Equal(t, 1, len(BySubject(otherSubject, 0, 50)))

	uassert.PanicsContains(t, cur, "offset too large", func() {
		BySubject(subject, 5000, 10)
	})
}

func TestRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("issuer")))
	RegisterSchema(cross(cur), "kyc-basic", "Basic identity check")

	out := Render("")
	uassert.True(t, len(out) > 0)
}
