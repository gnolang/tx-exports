package realmproof

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var carol = testutils.TestAddress("carol")

func TestRevokeOnlyOwner(cur realm, t *testing.T) {
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Attest(cross(cur), "gno.land/r/demo/revoke", VerdictSafe, hashA, "")

	// someone else cannot revoke
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrNotOwner, func() { Revoke(cross(cur), id) })

	// a realm acting on its own behalf cannot revoke a user's attestation
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/proxy"))
	uassert.AbortsWithMessage(t, cur, ErrNotOwner, func() { Revoke(cross(cur), id) })

	// unknown id
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrNotFound, func() { Revoke(cross(cur), 999999) })

	// owner can revoke, exactly once
	testing.SetRealm(testing.NewUserRealm(alice))
	Revoke(cross(cur), id)
	uassert.True(t, mustGet(id).Revoked)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrAlreadyRevoked, func() { Revoke(cross(cur), id) })
}

func TestRevokeThenReattest(cur realm, t *testing.T) {
	target := "gno.land/r/demo/reattest"
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(alice))
	id1 := Attest(cross(cur), target, VerdictSafe, hashA, "v1")

	// second active attestation is refused
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrAlreadyActive, func() {
		Attest(cross(cur), target, VerdictUnsafe, hashB, "v2")
	})

	// after revoking, the attester may publish a new one
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	Revoke(cross(cur), id1)
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(alice))
	id2 := Attest(cross(cur), target, VerdictUnsafe, hashB, "v2")
	uassert.NotEqual(t, id1, id2)

	all := GetAttestations(target)
	uassert.Equal(t, 2, len(all))
	uassert.True(t, all[0].Revoked)
	uassert.False(t, all[1].Revoked)
	uassert.Equal(t, "v2", all[1].Note)
}

func TestScoreIgnoresRevokedAndWarnings(cur realm, t *testing.T) {
	target := "gno.land/r/demo/score"
	p, n := Score(target)
	uassert.Equal(t, 0, p)
	uassert.Equal(t, 0, n)

	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(alice))
	idSafe := Attest(cross(cur), target, VerdictSafe, hashA, "")
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(bob))
	Attest(cross(cur), target, VerdictWarning, hashA, "")
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(carol))
	Attest(cross(cur), target, VerdictUnsafe, hashB, "")

	p, n = Score(target)
	uassert.Equal(t, 1, p)
	uassert.Equal(t, 1, n)

	// revoked safe verdict no longer counts
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	Revoke(cross(cur), idSafe)
	p, n = Score(target)
	uassert.Equal(t, 0, p)
	uassert.Equal(t, 1, n)
}

func TestGetAttestationsReturnsCopies(cur realm, t *testing.T) {
	uassert.Equal(t, 0, len(GetAttestations("gno.land/r/demo/nothing")))

	target := "gno.land/r/demo/copies"
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Attest(cross(cur), target, VerdictSafe, hashA, "orig")

	list := GetAttestations(target)
	list[0].Note = "tampered"
	list[0].Revoked = true
	uassert.Equal(t, "orig", mustGet(id).Note)
	uassert.False(t, mustGet(id).Revoked)
}
