package handlebar

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	adminAddr = address("g1vullr422ajvfc66erg77fg0hez8txrmgdvz92z")
	attester  = testutils.TestAddress("attester")
	alice     = testutils.TestAddress("alice")
	bob       = testutils.TestAddress("bob")
	mallory   = testutils.TestAddress("mallory")
	proofURL  = "https://github.com/rimurut12x-droid/handlebar/issues/1"
)

func reset(cur realm) {
	links = avl.NewTree()
	byAddr = avl.NewTree()
	claims = avl.NewTree()
	attesters = avl.NewTree()
	activity = nil
	totalLinks = 0
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	AddAttester(cross(cur), "github", attester)
}


func TestHappyPath(cur realm, t *testing.T) {
	reset(cur)

	testing.SetRealm(testing.NewUserRealm(alice))
	msg := Claim(cross(cur), "Alice@GitHub")
	uassert.True(t, strings.Contains(msg, "link "+alice.String()))
	uassert.True(t, HasOpenClaim("alice@github", alice))

	testing.SetRealm(testing.NewUserRealm(attester))
	Attest(cross(cur), "alice@github", alice, "583231", proofURL)

	uassert.Equal(t, alice, Resolve("alice@github"))
	uassert.Equal(t, alice, Resolve("@ALICE@github"))
	uassert.Equal(t, "alice@github", HandleOf(alice, "github"))
	uassert.Equal(t, "alice@github", Display(alice))
	uassert.Equal(t, bob.String(), Display(bob))
	uassert.Equal(t, 1, LinkCount())
	uassert.False(t, HasOpenClaim("alice@github", alice), "claim is consumed")

	l, ok := GetLink("alice@github")
	uassert.True(t, ok)
	uassert.Equal(t, "583231", l.ExtID)
	uassert.Equal(t, attester, l.Attester)
	uassert.Equal(t, proofURL, l.Proof)

	hs := HandlesOf(alice)
	uassert.Equal(t, 1, len(hs))
	uassert.Equal(t, "alice@github", hs[0])
}

func TestAttesterCannotLinkWithoutClaim(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(attester))
	uassert.AbortsWithMessage(t, cur, "no open claim for this address and handle", func() {
		Attest(cross(cur), "alice@github", alice, "1", proofURL)
	})
	// A claim by bob does not let the attester bind alice.
	testing.SetRealm(testing.NewUserRealm(bob))
	Claim(cross(cur), "alice@github")
	testing.SetRealm(testing.NewUserRealm(attester))
	uassert.AbortsWithMessage(t, cur, "no open claim for this address and handle", func() {
		Attest(cross(cur), "alice@github", alice, "1", proofURL)
	})
	uassert.Equal(t, address(""), Resolve("alice@github"))
}

func TestOnlyAttesterCanAttest(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), "alice@github")
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "caller is not an attester for github", func() {
		Attest(cross(cur), "alice@github", alice, "1", proofURL)
	})
	// An attester for github cannot attest another provider.
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), "alice_x@x")
	testing.SetRealm(testing.NewUserRealm(attester))
	uassert.AbortsWithMessage(t, cur, "caller is not an attester for x", func() {
		Attest(cross(cur), "alice_x@x", alice, "1", proofURL)
	})
}

func TestAttestInputChecks(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), "alice@github")
	testing.SetRealm(testing.NewUserRealm(attester))
	uassert.AbortsWithMessage(t, cur, "proof must be an https URL", func() {
		Attest(cross(cur), "alice@github", alice, "1", "javascript:alert(1)")
	})
	uassert.AbortsWithMessage(t, cur, "invalid external id", func() {
		Attest(cross(cur), "alice@github", alice, "", proofURL)
	})
	uassert.AbortsWithMessage(t, cur, "handle: invalid name for provider", func() {
		Attest(cross(cur), "al--ice@github", alice, "1", proofURL)
	})
}

func TestClaimExpires(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), "alice@github")
	testing.SkipHeights(ClaimTTL + 1)
	uassert.False(t, HasOpenClaim("alice@github", alice))
	testing.SetRealm(testing.NewUserRealm(attester))
	uassert.AbortsWithMessage(t, cur, "claim expired", func() {
		Attest(cross(cur), "alice@github", alice, "1", proofURL)
	})
}

func TestNewestProofWins(cur realm, t *testing.T) {
	reset(cur)
	// alice links the name, later the account (renamed/recycled) is proven by bob.
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), "shared@github")
	testing.SetRealm(testing.NewUserRealm(attester))
	Attest(cross(cur), "shared@github", alice, "100", proofURL)

	testing.SetRealm(testing.NewUserRealm(bob))
	Claim(cross(cur), "shared@github")
	testing.SetRealm(testing.NewUserRealm(attester))
	Attest(cross(cur), "shared@github", bob, "200", proofURL)

	uassert.Equal(t, bob, Resolve("shared@github"))
	uassert.Equal(t, "", HandleOf(alice, "github"))
	uassert.Equal(t, 0, len(HandlesOf(alice)))
	uassert.Equal(t, 1, LinkCount())
}

func TestOneHandlePerProvider(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), "first@github")
	Claim(cross(cur), "second@github")
	testing.SetRealm(testing.NewUserRealm(attester))
	Attest(cross(cur), "first@github", alice, "1", proofURL)
	Attest(cross(cur), "second@github", alice, "2", proofURL)

	uassert.Equal(t, "second@github", HandleOf(alice, "github"))
	uassert.Equal(t, address(""), Resolve("first@github"))
	uassert.Equal(t, 1, LinkCount())
}

func TestUnlink(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), "alice@github")
	testing.SetRealm(testing.NewUserRealm(attester))
	Attest(cross(cur), "alice@github", alice, "1", proofURL)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "not linked to caller", func() {
		Unlink(cross(cur), "alice@github")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "already linked to this address", func() {
		Claim(cross(cur), "alice@github")
	})
	Unlink(cross(cur), "alice@github")
	uassert.Equal(t, address(""), Resolve("alice@github"))
	uassert.Equal(t, 0, len(HandlesOf(alice)))
}

func TestCancelClaim(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), "alice@github")
	CancelClaim(cross(cur), "alice@github")
	uassert.False(t, HasOpenClaim("alice@github", alice))
	uassert.AbortsWithMessage(t, cur, "no open claim", func() {
		CancelClaim(cross(cur), "alice@github")
	})
}

func TestRevoke(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), "alice@github")
	testing.SetRealm(testing.NewUserRealm(attester))
	Attest(cross(cur), "alice@github", alice, "1", proofURL)

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "unauthorized", func() {
		Revoke(cross(cur), "alice@github", "spite")
	})
	testing.SetRealm(testing.NewUserRealm(attester))
	Revoke(cross(cur), "alice@github", "account deleted")
	uassert.Equal(t, address(""), Resolve("alice@github"))
}

func TestAdmin(cur realm, t *testing.T) {
	reset(cur)
	uassert.True(t, IsAttester("github", attester))
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "ownable: caller is not owner", func() {
		AddAttester(cross(cur), "github", mallory)
	})
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	uassert.AbortsWithMessage(t, cur, "unknown provider", func() {
		AddAttester(cross(cur), "myspace", attester)
	})
	RemoveAttester(cross(cur), "github", attester)
	uassert.False(t, IsAttester("github", attester))

	TransferAdmin(cross(cur), bob)
	uassert.Equal(t, bob, Admin())
	testing.SetRealm(testing.NewUserRealm(bob))
	TransferAdmin(cross(cur), adminAddr)
}

func TestRender(cur realm, t *testing.T) {
	reset(cur)
	home := Render("")
	uassert.True(t, strings.Contains(home, "Nothing yet"))

	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), "alice@github")
	page := Render("github/alice")
	uassert.True(t, strings.Contains(page, "Not linked yet"))
	uassert.True(t, strings.Contains(page, "issues/new?title=link%20"+alice.String()))

	testing.SetRealm(testing.NewUserRealm(attester))
	Attest(cross(cur), "alice@github", alice, "583231", proofURL)

	page = Render("github/alice")
	uassert.True(t, strings.Contains(page, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(page, "user id 583231"))
	uassert.Equal(t, page, Render("alice@github"))

	uassert.True(t, strings.Contains(Render(alice.String()), "alice@github"))
	uassert.True(t, strings.Contains(Render("attesters"), attester.String()))
	uassert.True(t, strings.Contains(Render(""), "| linked | [alice@github]"))
	uassert.True(t, strings.Contains(Render("bad`[x](y)@github"), "Invalid handle"))
	uassert.False(t, strings.Contains(Render("bad`[x](y)@github"), "[x](y)"))
}
