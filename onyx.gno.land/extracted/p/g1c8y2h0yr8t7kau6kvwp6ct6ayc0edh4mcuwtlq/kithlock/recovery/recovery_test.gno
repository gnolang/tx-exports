package recovery

import (
	"testing"
)

const (
	ownerAddr    = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	newOwnerAddr = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	guardian1    = address("g1f4v282mwyhu29afke4vq5r2xzcm6z3ftnugcnv")
	guardian2    = address("g127jydsh6cms3lrtdenydxsckh23a8d6emqcvfa")
	guardian3    = address("g1q6jrp203fq0239pv38sdq3y3urvd6vt5azacpv")
	strangerAddr = address("g13d7jc32adhc39erm5me38w5v7ej7lpvlnqjk73")
)

func TestNewPolicyValidation(t *testing.T) {
	// Valid 2-of-3 policy
	pol, err := NewPolicy(ownerAddr, []address{guardian1, guardian2, guardian3}, 2, 10)
	if err != nil {
		t.Fatalf("expected valid policy, got error: %v", err)
	}
	if pol.Owner() != ownerAddr {
		t.Fatalf("expected owner %s, got %s", ownerAddr, pol.Owner())
	}
	if pol.Threshold() != 2 || pol.TimelockBlocks() != 10 {
		t.Fatalf("unexpected threshold/timelock: %d / %d", pol.Threshold(), pol.TimelockBlocks())
	}

	// Owner cannot be guardian
	if _, err := NewPolicy(ownerAddr, []address{ownerAddr, guardian1}, 1, 5); err != ErrOwnerAsGuardian {
		t.Fatalf("expected ErrOwnerAsGuardian, got %v", err)
	}

	// Duplicate guardian
	if _, err := NewPolicy(ownerAddr, []address{guardian1, guardian1}, 1, 5); err != ErrDuplicateGuardian {
		t.Fatalf("expected ErrDuplicateGuardian, got %v", err)
	}

	// Invalid threshold
	if _, err := NewPolicy(ownerAddr, []address{guardian1, guardian2}, 3, 5); err != ErrInvalidThreshold {
		t.Fatalf("expected ErrInvalidThreshold, got %v", err)
	}
	if _, err := NewPolicy(ownerAddr, []address{guardian1, guardian2}, 0, 5); err != ErrInvalidThreshold {
		t.Fatalf("expected ErrInvalidThreshold for 0, got %v", err)
	}
}

func TestFullRecoveryLifecycleWithTimelock(t *testing.T) {
	testing.SetHeight(100)

	pol, err := NewPolicy(ownerAddr, []address{guardian1, guardian2, guardian3}, 2, 10)
	if err != nil {
		t.Fatalf("NewPolicy failed: %v", err)
	}

	// Stranger cannot initiate
	if err := pol.InitiateRecovery(strangerAddr, newOwnerAddr); err != ErrNotGuardian {
		t.Fatalf("expected ErrNotGuardian, got %v", err)
	}

	// Guardian 1 initiates -> 1/2 approvals
	if err := pol.InitiateRecovery(guardian1, newOwnerAddr); err != nil {
		t.Fatalf("InitiateRecovery failed: %v", err)
	}
	if pol.ActiveProposal().IsQuorumMet() {
		t.Fatalf("quorum should not be met with 1/2 approvals")
	}

	// Duplicate approval by Guardian 1 rejected
	if err := pol.ApproveRecovery(guardian1); err != ErrAlreadyApproved {
		t.Fatalf("expected ErrAlreadyApproved, got %v", err)
	}

	// Cannot execute before quorum
	if _, err := pol.ExecuteRecovery(guardian1); err != ErrThresholdNotMet {
		t.Fatalf("expected ErrThresholdNotMet, got %v", err)
	}

	// Advance 2 blocks, then Guardian 2 approves -> quorum met at height 102, execute after 112
	testing.SetHeight(102)
	if err := pol.ApproveRecovery(guardian2); err != nil {
		t.Fatalf("ApproveRecovery failed: %v", err)
	}
	prop := pol.ActiveProposal()
	if !prop.IsQuorumMet() || prop.ExecuteAfter != 112 {
		t.Fatalf("expected quorum met with ExecuteAfter=112, got met=%v after=%d", prop.IsQuorumMet(), prop.ExecuteAfter)
	}

	// Cannot execute during timelock
	testing.SetHeight(111)
	if pol.CanExecute() {
		t.Fatalf("should not be executable at height 111")
	}
	if _, err := pol.ExecuteRecovery(newOwnerAddr); err != ErrTimelockNotElapsed {
		t.Fatalf("expected ErrTimelockNotElapsed, got %v", err)
	}

	// Execute after timelock elapses
	testing.SetHeight(112)
	if !pol.CanExecute() {
		t.Fatalf("expected CanExecute=true at height 112")
	}
	transferred, err := pol.ExecuteRecovery(newOwnerAddr)
	if err != nil {
		t.Fatalf("ExecuteRecovery failed: %v", err)
	}
	if transferred != newOwnerAddr || pol.Owner() != newOwnerAddr {
		t.Fatalf("expected owner %s, got %s", newOwnerAddr, pol.Owner())
	}
	if pol.ActiveProposal() != nil {
		t.Fatalf("expected active proposal to be cleared after execution")
	}
	if pol.RecoveryCount() != 1 {
		t.Fatalf("expected recoveryCount=1, got %d", pol.RecoveryCount())
	}
}

func TestOwnerCanCancelRecoveryDuringTimelock(t *testing.T) {
	testing.SetHeight(200)

	pol, err := NewPolicy(ownerAddr, []address{guardian1, guardian2}, 2, 20)
	if err != nil {
		t.Fatalf("NewPolicy failed: %v", err)
	}

	if err := pol.InitiateRecovery(guardian1, newOwnerAddr); err != nil {
		t.Fatalf("InitiateRecovery failed: %v", err)
	}
	if err := pol.ApproveRecovery(guardian2); err != nil {
		t.Fatalf("ApproveRecovery failed: %v", err)
	}

	// Guardian cannot cancel
	if err := pol.CancelRecovery(guardian1); err != ErrUnauthorized {
		t.Fatalf("expected ErrUnauthorized for guardian cancel, got %v", err)
	}

	// Owner vetoes the malicious recovery
	if err := pol.CancelRecovery(ownerAddr); err != nil {
		t.Fatalf("CancelRecovery failed: %v", err)
	}
	if pol.ActiveProposal() != nil {
		t.Fatalf("expected active proposal to be nil after cancel")
	}
	if pol.Owner() != ownerAddr {
		t.Fatalf("owner should remain unchanged")
	}
}

func TestManageGuardians(t *testing.T) {
	pol, err := NewPolicy(ownerAddr, []address{guardian1, guardian2}, 2, 5)
	if err != nil {
		t.Fatalf("NewPolicy failed: %v", err)
	}

	// Cannot remove guardian when len == threshold
	if err := pol.RemoveGuardian(ownerAddr, guardian2); err != ErrCannotRemoveGuardian {
		t.Fatalf("expected ErrCannotRemoveGuardian, got %v", err)
	}

	// Add third guardian, then remove second
	if err := pol.AddGuardian(ownerAddr, guardian3); err != nil {
		t.Fatalf("AddGuardian failed: %v", err)
	}
	if err := pol.RemoveGuardian(ownerAddr, guardian2); err != nil {
		t.Fatalf("RemoveGuardian failed: %v", err)
	}
	if pol.IsGuardian(guardian2) || !pol.IsGuardian(guardian3) {
		t.Fatalf("unexpected guardian membership after update")
	}
}
