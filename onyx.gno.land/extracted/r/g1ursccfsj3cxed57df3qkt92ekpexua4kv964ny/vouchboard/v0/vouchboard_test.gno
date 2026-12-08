package vouchboard

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	assay "gno.land/r/g1ursccfsj3cxed57df3qkt92ekpexua4kv964ny/assay/v0"
)

// reset empties the board. The Assay registry keeps its state across tests,
// so each test uses its own poster and issuer addresses.
func reset() {
	posts = avl.NewTree()
	nextID = 1
	trusted = []address{owner}
}

func TestUnvouchedCannotPost(cur realm, t *testing.T) {
	reset()
	stranger := testutils.TestAddress("stranger")

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "no valid 'kyc-basic' attestation", func() {
		PostMessage(cross(cur), "hello")
	})
	uassert.Equal(t, 0, posts.Size())
}

func TestVouchedCanPost(cur realm, t *testing.T) {
	reset()
	poster := testutils.TestAddress("poster1")

	testing.SetRealm(testing.NewUserRealm(owner))
	if _, ok := assay.GetSchema(schema); !ok {
		assay.RegisterSchema(cross(cur), schema, "Basic identity check")
	}
	assay.Attest(cross(cur), poster, schema, "level=1", 0)

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.NotAborts(t, cur, func() {
		PostMessage(cross(cur), "first!")
	})
	uassert.Equal(t, 1, posts.Size())
	uassert.True(t, strings.Contains(Render(""), "first!"))
}

func TestUntrustedIssuerIsNotEnough(cur realm, t *testing.T) {
	reset()
	otherIssuer := testutils.TestAddress("issuer2")
	poster := testutils.TestAddress("poster2")

	testing.SetRealm(testing.NewUserRealm(owner))
	if _, ok := assay.GetSchema(schema); !ok {
		assay.RegisterSchema(cross(cur), schema, "Basic identity check")
	}

	// A claim from an issuer the board does not trust does not open the gate.
	testing.SetRealm(testing.NewUserRealm(otherIssuer))
	assay.Attest(cross(cur), poster, schema, "", 0)

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsContains(t, cur, "no valid 'kyc-basic' attestation", func() {
		PostMessage(cross(cur), "let me in")
	})

	// Once the owner trusts that issuer, the same claim is enough.
	testing.SetRealm(testing.NewUserRealm(owner))
	AddTrustedIssuer(cross(cur), otherIssuer)

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.NotAborts(t, cur, func() {
		PostMessage(cross(cur), "now I can post")
	})
	uassert.Equal(t, 1, posts.Size())
}

func TestOwnerOnlyAndCap(cur realm, t *testing.T) {
	reset()
	rando := testutils.TestAddress("rando")

	testing.SetRealm(testing.NewUserRealm(rando))
	uassert.AbortsContains(t, cur, "only the owner", func() {
		AddTrustedIssuer(cross(cur), rando)
	})

	testing.SetRealm(testing.NewUserRealm(owner))
	for i := 0; i < 9; i++ {
		AddTrustedIssuer(cross(cur), testutils.TestAddress("trusted"+string(rune('a'+i))))
	}
	uassert.Equal(t, 10, len(TrustedIssuers()))

	uassert.AbortsContains(t, cur, "too many trusted issuers", func() {
		AddTrustedIssuer(cross(cur), testutils.TestAddress("onetoomany"))
	})
}

func TestMessageLimits(cur realm, t *testing.T) {
	reset()
	poster := testutils.TestAddress("poster3")

	testing.SetRealm(testing.NewUserRealm(owner))
	if _, ok := assay.GetSchema(schema); !ok {
		assay.RegisterSchema(cross(cur), schema, "Basic identity check")
	}
	assay.Attest(cross(cur), poster, schema, "", 0)

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsContains(t, cur, "message must be", func() {
		PostMessage(cross(cur), "")
	})

	long := ""
	for i := 0; i < 300; i++ {
		long += "x"
	}
	uassert.AbortsContains(t, cur, "message must be", func() {
		PostMessage(cross(cur), long)
	})
	uassert.Equal(t, 0, posts.Size())
}
