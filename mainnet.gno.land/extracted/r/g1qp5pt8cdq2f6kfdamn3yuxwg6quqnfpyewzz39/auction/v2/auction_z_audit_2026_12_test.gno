package auction

// Regression tests for the one finding of the portfolio audit of 2026-12-04
// (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md) that v2 fixes: W2D-8, the admin
// setters taking an address. Each refusal case below FAILS on v1's bytes
// (v1 accepts the address); the positive controls pass on both.
//
// This file sorts after auction_test.gno, so the stateful suite runs first and
// its absolute assertions are undisturbed. Every test restores the admin,
// pending admin and fee recipient it found.

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var auNext = testutils.TestAddress("auw2d8next")

func auUpper(a address) address { return address(strings.ToUpper(string(a))) }

// testing.SetRealm is frame-keyed, so every entrypoint call below is armed
// inline in the test function's own frame, never inside a uassert closure.

// W2D-8a. The uppercase spelling, a non-address and the empty address are
// refused as admin successor, and nothing is staged.
func TestAudit202612_W2D8a_TransferAdminRefusesNonCanonical(cur realm, t *testing.T) {
	begin()
	savedAdmin, savedPending, savedFR := admin, pendingAdmin, feeRecipient
	defer func() { admin, pendingAdmin, feeRecipient = savedAdmin, savedPending, savedFR }()
	up := auUpper(auNext)
	if !up.IsValid() || up == auNext {
		t.Fatalf("control: the uppercase spelling must pass IsValid and differ from the lowercase one")
	}
	for _, bad := range []address{up, address("g1-not-an-address"), address("")} {
		testing.SetRealm(testing.NewUserRealm(admin))
		testing.SetOriginCaller(admin)
		testing.SetOriginSend(nil)
		uassert.AbortsWithMessage(t, cur, "successor must be a valid address, written in lowercase", func() {
			TransferAdmin(cross(cur), bad)
		}, "successor "+string(bad))
	}
	uassert.Equal(t, savedPending, PendingAdmin(), "a refused successor must not be staged")
}

// W2D-8b. The same three are refused as fee recipient, and the recipient is
// unchanged.
func TestAudit202612_W2D8b_SetFeeRecipientRefusesNonCanonical(cur realm, t *testing.T) {
	begin()
	savedAdmin, savedPending, savedFR := admin, pendingAdmin, feeRecipient
	defer func() { admin, pendingAdmin, feeRecipient = savedAdmin, savedPending, savedFR }()
	for _, bad := range []address{auUpper(auNext), address("g1-not-an-address"), address("")} {
		testing.SetRealm(testing.NewUserRealm(admin))
		testing.SetOriginCaller(admin)
		testing.SetOriginSend(nil)
		uassert.AbortsWithMessage(t, cur, "recipient must be a valid address, written in lowercase", func() {
			SetFeeRecipient(cross(cur), bad)
		}, "recipient "+string(bad))
	}
	uassert.Equal(t, savedFR, FeeRecipient(), "a refused recipient must not be set")
}

// W2D-8c. This realm's own address can never call AcceptAdmin, WithdrawFees
// or SweepDenom, so it is refused in both roles.
func TestAudit202612_W2D8c_ThisRealmIsNeitherAdminNorFeeRecipient(cur realm, t *testing.T) {
	begin()
	savedAdmin, savedPending, savedFR := admin, pendingAdmin, feeRecipient
	defer func() { admin, pendingAdmin, feeRecipient = savedAdmin, savedPending, savedFR }()
	if !Address().IsValid() || string(Address()) != strings.ToLower(string(Address())) {
		t.Fatalf("control: this realm's address must itself be canonical, so only the self check can refuse it")
	}
	testing.SetRealm(testing.NewUserRealm(admin))
	testing.SetOriginCaller(admin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the admin", func() {
		TransferAdmin(cross(cur), Address())
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	testing.SetOriginCaller(admin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the fee recipient", func() {
		SetFeeRecipient(cross(cur), Address())
	})
	uassert.Equal(t, savedPending, PendingAdmin(), "a refused successor must not be staged")
	uassert.Equal(t, savedFR, FeeRecipient(), "a refused recipient must not be set")
}

// Positive control (passes on v1 and v2): a canonical successor is staged and
// can accept; a canonical recipient is set and is the one WithdrawFees admits.
func TestAudit202612_W2D8d_CanonicalAddressesStillWork(cur realm, t *testing.T) {
	begin() // the realm holds what it owes, so a WithdrawFees below can pay
	savedAdmin, savedPending, savedFR := admin, pendingAdmin, feeRecipient
	defer func() { admin, pendingAdmin, feeRecipient = savedAdmin, savedPending, savedFR }()

	testing.SetRealm(testing.NewUserRealm(admin))
	testing.SetOriginCaller(admin)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), auNext)
	uassert.Equal(t, auNext, PendingAdmin())
	testing.SetRealm(testing.NewUserRealm(auNext))
	testing.SetOriginCaller(auNext)
	testing.SetOriginSend(nil)
	uassert.NotAborts(t, cur, func() { AcceptAdmin(cross(cur)) }, "the nominated successor must be able to accept")
	uassert.Equal(t, auNext, Admin())

	testing.SetRealm(testing.NewUserRealm(auNext))
	testing.SetOriginCaller(auNext)
	testing.SetOriginSend(nil)
	SetFeeRecipient(cross(cur), auNext)
	uassert.Equal(t, auNext, FeeRecipient())
	testing.SetRealm(testing.NewUserRealm(auNext))
	testing.SetOriginCaller(auNext)
	testing.SetOriginSend(nil)
	r := revive(func() { WithdrawFees(cross(cur)) })
	// Past the recipient gate, the only refusal left is an empty pot.
	if msg, ok := r.(string); r != nil && (!ok || msg != "no fees accrued") {
		t.Errorf("the named fee recipient must pass the recipient gate; got: %v", r)
	}
}
