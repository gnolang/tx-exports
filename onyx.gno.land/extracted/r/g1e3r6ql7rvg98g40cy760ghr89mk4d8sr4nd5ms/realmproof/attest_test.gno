package realmproof

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

const (
	hashA = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
	hashB = "60303ae22b998861bce3b28f33eec1be758a213c86c93c076dbe9f558c11c752"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

// Note: testing.SetRealm applies to the calling frame, so it must be called
// directly in the test (not in a helper), and after SetOriginSend.
func deposit(n int64) chain.Coins { return chain.Coins{{Denom: "ugnot", Amount: n}} }

func TestAttestHappyPath(cur realm, t *testing.T) {
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Attest(cross(cur), "gno.land/r/demo/foo", VerdictSafe, hashA, "looks fine")

	v := attestations.Get(idKey(id))
	urequire.True(t, v != nil, "attestation stored")
	a := v.(*Attestation)
	uassert.Equal(t, "gno.land/r/demo/foo", a.Target)
	uassert.Equal(t, alice.String(), a.Attester.String())
	uassert.Equal(t, int(VerdictSafe), int(a.Verdict))
	uassert.Equal(t, hashA, a.EvidenceHash)
	uassert.Equal(t, "looks fine", a.Note)
	uassert.Equal(t, MinDeposit, a.Deposit)
	uassert.False(t, a.Revoked)

	// target index and active index updated
	ids := byTarget.Get("gno.land/r/demo/foo").([]uint64)
	uassert.Equal(t, 1, len(ids))
	uassert.Equal(t, id, ids[0])
	uassert.True(t, active.Has(activeKey("gno.land/r/demo/foo", alice)))

	// a different attester can attest the same target; /p/ targets allowed;
	// a deposit above the minimum is accepted and recorded.
	testing.SetOriginSend(deposit(MinDeposit * 3))
	testing.SetRealm(testing.NewUserRealm(bob))
	id2 := Attest(cross(cur), "gno.land/r/demo/foo", VerdictUnsafe, hashB, "")
	uassert.Equal(t, id+1, id2)
	uassert.Equal(t, 2, len(byTarget.Get("gno.land/r/demo/foo").([]uint64)))
	uassert.Equal(t, MinDeposit*3, attestations.Get(idKey(id2)).(*Attestation).Deposit)

	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(bob))
	Attest(cross(cur), "gno.land/p/demo/avl", VerdictWarning, hashA, "")
}

func TestAttestRejectsBadTarget(cur realm, t *testing.T) {
	for _, target := range []string{"", "gno.land/x/foo", "github.com/foo", "gno.land/r/", "gno.land/r/a|b", "gno.land/r/a b", "gno.land/r/x)](http://evil)", "gno.land/r/" + strings.Repeat("a", 300)} {
		testing.SetOriginSend(deposit(MinDeposit))
		testing.SetRealm(testing.NewUserRealm(alice))
		uassert.AbortsWithMessage(t, cur, ErrBadTarget, func() {
			Attest(cross(cur), target, VerdictSafe, hashA, "")
		}, "target "+target)
	}
}

func TestAttestRejectsBadVerdict(cur realm, t *testing.T) {
	for _, v := range []uint8{0, 4, 255} {
		testing.SetOriginSend(deposit(MinDeposit))
		testing.SetRealm(testing.NewUserRealm(alice))
		uassert.AbortsWithMessage(t, cur, ErrBadVerdict, func() {
			Attest(cross(cur), "gno.land/r/demo/verdict", v, hashA, "")
		})
	}
}

func TestAttestRejectsBadEvidenceHash(cur realm, t *testing.T) {
	bad := []string{
		"",
		hashA[:63],             // too short
		hashA + "0",            // too long
		strings.ToUpper(hashA), // uppercase not allowed
		"g" + hashA[1:],        // non-hex char
		"0x" + hashA[2:],       // prefix not allowed
	}
	for _, h := range bad {
		testing.SetOriginSend(deposit(MinDeposit))
		testing.SetRealm(testing.NewUserRealm(alice))
		uassert.AbortsWithMessage(t, cur, ErrBadEvidence, func() {
			Attest(cross(cur), "gno.land/r/demo/evidence", VerdictSafe, h, "")
		}, "hash "+h)
	}
}

func TestAttestNoteLength(cur realm, t *testing.T) {
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrNoteTooLong, func() {
		Attest(cross(cur), "gno.land/r/demo/note", VerdictSafe, hashA, strings.Repeat("x", 281))
	})
	// exactly 280 is fine
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(alice))
	Attest(cross(cur), "gno.land/r/demo/note", VerdictSafe, hashA, strings.Repeat("x", 280))
}

func TestAttestRequiresDeposit(cur realm, t *testing.T) {
	for _, coins := range []chain.Coins{nil, deposit(MinDeposit - 1), {{Denom: "uother", Amount: MinDeposit}}} {
		testing.SetOriginSend(coins)
		testing.SetRealm(testing.NewUserRealm(alice))
		uassert.AbortsWithMessage(t, cur, ErrLowDeposit, func() {
			Attest(cross(cur), "gno.land/r/demo/deposit", VerdictSafe, hashA, "")
		})
	}
}

func TestAttestOneActivePerTarget(cur realm, t *testing.T) {
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(alice))
	Attest(cross(cur), "gno.land/r/demo/once", VerdictSafe, hashA, "")
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrAlreadyActive, func() {
		Attest(cross(cur), "gno.land/r/demo/once", VerdictUnsafe, hashB, "changed my mind")
	})
}

func TestAttestMustBeDirectUserCall(cur realm, t *testing.T) {
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/proxy"))
	uassert.AbortsWithMessage(t, cur, ErrNotDirect, func() {
		Attest(cross(cur), "gno.land/r/demo/proxied", VerdictSafe, hashA, "")
	})
}
