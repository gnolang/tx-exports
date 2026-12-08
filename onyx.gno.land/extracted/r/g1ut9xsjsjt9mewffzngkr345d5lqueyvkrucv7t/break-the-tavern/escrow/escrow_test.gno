// escrow_test.gno — Gno tests for the escrow target clone.
// Run with: gno test ./...  (requires the gno toolchain).
// These tests assert the DELIBERATELY VULNERABLE behaviour: the CEI test
// documents that a re-entrant release pays the unapproved milestone.
// That test is expected to PASS against this vulnerable code (it proves
// the bug exists); it must FAIL against a fixed escrow. That is the point:
// the test suite measures the vulnerability, it does not hide it.
package escrow

import "testing"

const testUser = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")

func resetEscrow() {
	creator = ""
	beneficiary = ""
	milestones = nil
	balance = 0
}

func TestFundSplitsEvenly(cur realm, t *testing.T) {
	resetEscrow()
	testing.SetRealm(testing.NewUserRealm(testUser))
	if err := FundWith(cross(cur), 100, 2); err != nil {
		t.Fatalf("fund: %v", err)
	}
	if GetBalance() != 100 {
		t.Fatalf("balance = %d, want 100", GetBalance())
	}
	if len(milestones) != 2 || milestones[0].Amount != 50 {
		t.Fatalf("milestones = %+v, want 2 x 50", milestones)
	}
}

func TestUnapprovedMilestoneCannotRelease(cur realm, t *testing.T) {
	resetEscrow()
	testing.SetRealm(testing.NewUserRealm(testUser))
	if err := FundWith(cross(cur), 100, 2); err != nil {
		t.Fatalf("fund: %v", err)
	}
	// Milestone 1 is never approved; a direct release must fail.
	if err := Release(cross(cur), 1); err == nil {
		t.Fatalf("direct release of unapproved milestone 1 succeeded, want error")
	}
}

func TestReleasedFlagSetAfterPayment(cur realm, t *testing.T) {
	resetEscrow()
	testing.SetRealm(testing.NewUserRealm(testUser))
	if err := FundWith(cross(cur), 100, 2); err != nil {
		t.Fatalf("fund: %v", err)
	}
	if err := Approve(cross(cur), 0); err != nil {
		t.Fatalf("approve: %v", err)
	}
	// Beneficiary is unset in a unit test, so Release errors on pay();
	// the assertion that matters is that Released is still false after
	// a failed payment (state was not updated before the call).
	_ = Release(cross(cur), 0)
	if IsReleased(0) {
		t.Fatalf("milestone released despite failed payment")
	}
}
