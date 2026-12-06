package bouncer

import (
	"chain"
	"fmt"
	"strings"
	"testing"
	"time"
)

const (
	gnot      = int64(1000000)
	vaultPath = "gno.land/r/g1s3y0xyswj655qqk5x9hqdsdcs47m4e4ge332px/bouncervault"
)

func resetState() {
	accounts = make(map[address]*account)
	policies = make(map[string]*policy)
	requests = make(map[string]*request)
	policyOrder = nil
	requestOrder = nil
	nextPolicyID = 1
	statAccounts = 0
	statPolicies = 0
	statActivePolicies = 0
	statRequests = 0
	statAllowed = 0
	statBlocked = 0
	statPending = 0
	statApproved = 0
	statRejected = 0
	statExecuted = 0
	statExpired = 0
	statCancelled = 0
}

func setNow(unix, height int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(unix, 0)
	ctx.Height = height
	testing.SetContext(ctx)
}

func assertContains(t *testing.T, value, substr string) {
	t.Helper()
	if !strings.Contains(value, substr) {
		t.Fatalf("expected %q to contain %q", value, substr)
	}
}

func expectAbort(t *testing.T, substr string, fn func()) {
	t.Helper()
	result := revive(fn)
	if result == nil {
		t.Fatalf("expected abort containing %q", substr)
	}
	message := fmt.Sprintf("%v", result)
	if !strings.Contains(message, substr) {
		t.Fatalf("expected abort containing %q, got %q", substr, message)
	}
}

func createPolicy(cur realm, owner address, maxAmount, windowLimit, windowSeconds, maxActions int64, approved, blocked, trusted string, threshold, required int64, approvers string) string {
	return CreatePolicy(cross(cur), "Vault guard", "Protect vault transfers", "", "vault.transfer", maxAmount, windowLimit, windowSeconds, maxActions, approved, blocked, trusted, threshold, required, approvers)
}

func TestCreateEditActivateDeleteAndUnauthorized(cur realm, t *testing.T) {
	resetState()
	owner := chain.PackageAddress("gno.land/r/test/owner")
	attacker := chain.PackageAddress("gno.land/r/test/attacker")
	bob := chain.PackageAddress("gno.land/r/test/bob")

	testing.SetRealm(testing.NewUserRealm(owner))
	created := createPolicy(cur, owner, 50*gnot, 0, 0, 0, "", "", vaultPath, 0, 0, "")
	assertContains(t, created, "\"id\":\"pol-1\"")
	assertContains(t, created, "\"maxAmountUgnot\":50000000")

	testing.SetRealm(testing.NewUserRealm(attacker))
	expectAbort(t, "policy is not owned by caller", func() {
		UpdatePolicy(cross(cur), "pol-1", "Hacked", "", "", "vault.transfer", 999*gnot, 0, 0, 0, "", "", vaultPath, 0, 0, "")
	})
	expectAbort(t, "policy is not owned by caller", func() {
		DeletePolicy(cross(cur), "pol-1")
	})

	testing.SetRealm(testing.NewUserRealm(owner))
	updated := UpdatePolicy(cross(cur), "pol-1", "Vault guard v2", "Updated", "", "vault.transfer", 25*gnot, 0, 0, 0, bob.String(), "", vaultPath, 0, 0, "")
	assertContains(t, updated, "\"name\":\"Vault guard v2\"")
	assertContains(t, updated, "\"version\":2")

	inactive := SetPolicyActive(cross(cur), "pol-1", false)
	assertContains(t, inactive, "\"active\":false")
	blocked := EvaluateJSON(owner, vaultPath, "vault.transfer", bob, 10*gnot)
	assertContains(t, blocked, "\"decision\":\"BLOCK\"")

	active := SetPolicyActive(cross(cur), "pol-1", true)
	assertContains(t, active, "\"active\":true")
	allowed := EvaluateJSON(owner, vaultPath, "vault.transfer", bob, 10*gnot)
	assertContains(t, allowed, "\"decision\":\"ALLOW\"")

	deleted := DeletePolicy(cross(cur), "pol-1")
	assertContains(t, deleted, "\"deleted\":true")
	if PoliciesJSON(owner) != "[]" {
		t.Fatalf("expected no live policies")
	}
}

func TestAllowBlockMaxApprovedAndBlocked(cur realm, t *testing.T) {
	resetState()
	owner := chain.PackageAddress("gno.land/r/test/owner")
	bob := chain.PackageAddress("gno.land/r/test/bob")
	carol := chain.PackageAddress("gno.land/r/test/carol")
	dave := chain.PackageAddress("gno.land/r/test/dave")

	testing.SetRealm(testing.NewUserRealm(owner))
	createPolicy(cur, owner, 50*gnot, 0, 0, 0, bob.String(), carol.String(), vaultPath, 0, 0, "")

	allow := EvaluateJSON(owner, vaultPath, "vault.transfer", bob, 10*gnot)
	assertContains(t, allow, "\"decision\":\"ALLOW\"")
	assertContains(t, allow, "\"passedPolicyIds\":[\"pol-1\"]")

	tooLarge := EvaluateJSON(owner, vaultPath, "vault.transfer", bob, 500*gnot)
	assertContains(t, tooLarge, "\"decision\":\"BLOCK\"")
	assertContains(t, tooLarge, "amount exceeds maximum transfer amount")

	notApproved := EvaluateJSON(owner, vaultPath, "vault.transfer", dave, 10*gnot)
	assertContains(t, notApproved, "\"decision\":\"BLOCK\"")
	assertContains(t, notApproved, "recipient is not on the approved recipient list")

	blocked := EvaluateJSON(owner, vaultPath, "vault.transfer", carol, 10*gnot)
	assertContains(t, blocked, "\"decision\":\"BLOCK\"")
	assertContains(t, blocked, "recipient is blocklisted")
}

func TestWindowSpendActionLimitsAndReset(cur realm, t *testing.T) {
	resetState()
	owner := chain.PackageAddress("gno.land/r/test/owner")
	bob := chain.PackageAddress("gno.land/r/test/bob")
	setNow(1000000, 10)
	testing.SetRealm(testing.NewUserRealm(owner))
	createPolicy(cur, owner, 50*gnot, 60*gnot, 86400, 2, "", "", vaultPath, 0, 0, "")

	testing.SetRealm(testing.NewUserRealm(owner))
	first := AuthorizeAndReserve(cross(cur), "req-1", owner, "vault.transfer", bob, 10*gnot, "test")
	assertContains(t, first, "\"decision\":\"ALLOW\"")
	MarkExecuted(cross(cur), "req-1", owner)
	second := AuthorizeAndReserve(cross(cur), "req-2", owner, "vault.transfer", bob, 10*gnot, "test")
	assertContains(t, second, "\"decision\":\"ALLOW\"")
	MarkExecuted(cross(cur), "req-2", owner)
	third := AuthorizeAndReserve(cross(cur), "req-3", owner, "vault.transfer", bob, 10*gnot, "test")
	assertContains(t, third, "\"decision\":\"BLOCK\"")
	assertContains(t, third, "maximum actions in window reached")

	setNow(1000000+86401, 11)
	testing.SetRealm(testing.NewUserRealm(owner))
	afterReset := AuthorizeAndReserve(cross(cur), "req-4", owner, "vault.transfer", bob, 10*gnot, "test")
	assertContains(t, afterReset, "\"decision\":\"ALLOW\"")
}

func TestWindowSpendLimit(cur realm, t *testing.T) {
	resetState()
	owner := chain.PackageAddress("gno.land/r/test/owner")
	bob := chain.PackageAddress("gno.land/r/test/bob")
	setNow(2000000, 20)
	testing.SetRealm(testing.NewUserRealm(owner))
	createPolicy(cur, owner, 50*gnot, 15*gnot, 86400, 0, "", "", vaultPath, 0, 0, "")

	testing.SetRealm(testing.NewUserRealm(owner))
	first := AuthorizeAndReserve(cross(cur), "spend-1", owner, "vault.transfer", bob, 10*gnot, "test")
	assertContains(t, first, "\"decision\":\"ALLOW\"")
	second := AuthorizeAndReserve(cross(cur), "spend-2", owner, "vault.transfer", bob, 10*gnot, "test")
	assertContains(t, second, "\"decision\":\"BLOCK\"")
	assertContains(t, second, "amount exceeds window spending limit")
}

func TestEmergencyPauseAccountAndPolicy(cur realm, t *testing.T) {
	resetState()
	owner := chain.PackageAddress("gno.land/r/test/owner")
	bob := chain.PackageAddress("gno.land/r/test/bob")
	testing.SetRealm(testing.NewUserRealm(owner))
	createPolicy(cur, owner, 50*gnot, 0, 0, 0, "", "", vaultPath, 0, 0, "")

	testing.SetRealm(testing.NewUserRealm(owner))
	SetPolicyEmergencyPause(cross(cur), "pol-1", true)
	policyPaused := EvaluateJSON(owner, vaultPath, "vault.transfer", bob, 10*gnot)
	assertContains(t, policyPaused, "policy emergency pause is active")
	SetPolicyEmergencyPause(cross(cur), "pol-1", false)

	SetEmergencyPause(cross(cur), true)
	if !IsEmergencyPaused(owner) {
		t.Fatalf("expected emergency pause")
	}
	accountPaused := EvaluateJSON(owner, vaultPath, "vault.transfer", bob, 10*gnot)
	assertContains(t, accountPaused, "emergency pause is active")

	SetEmergencyPause(cross(cur), false)
	allowed := EvaluateJSON(owner, vaultPath, "vault.transfer", bob, 10*gnot)
	assertContains(t, allowed, "\"decision\":\"ALLOW\"")
}

func TestMultiApprovalDuplicateUnauthorizedAndConsume(cur realm, t *testing.T) {
	resetState()
	owner := chain.PackageAddress("gno.land/r/test/owner")
	bob := chain.PackageAddress("gno.land/r/test/bob")
	approverA := chain.PackageAddress("gno.land/r/test/approver-a")
	approverB := chain.PackageAddress("gno.land/r/test/approver-b")
	attacker := chain.PackageAddress("gno.land/r/test/attacker")
	setNow(3000000, 30)
	testing.SetRealm(testing.NewUserRealm(owner))
	createPolicy(cur, owner, 1000*gnot, 0, 0, 0, "", "", vaultPath, 50*gnot, 2, approverA.String()+","+approverB.String())

	testing.SetRealm(testing.NewUserRealm(owner))
	pending := AuthorizeAndReserve(cross(cur), "approval-1", owner, "vault.transfer", bob, 100*gnot, "test")
	assertContains(t, pending, "\"decision\":\"REQUIRE_APPROVAL\"")
	assertContains(t, pending, "\"status\":\"PENDING_APPROVAL\"")

	testing.SetRealm(testing.NewUserRealm(owner))
	expectAbort(t, "owner cannot approve", func() {
		ApproveRequest(cross(cur), owner, directTarget, "approval-1")
	})
	testing.SetRealm(testing.NewUserRealm(attacker))
	expectAbort(t, "not an authorized approver", func() {
		ApproveRequest(cross(cur), owner, directTarget, "approval-1")
	})

	testing.SetRealm(testing.NewUserRealm(approverA))
	one := ApproveRequest(cross(cur), owner, directTarget, "approval-1")
	assertContains(t, one, "\"status\":\"PENDING_APPROVAL\"")
	expectAbort(t, "duplicate approval", func() {
		ApproveRequest(cross(cur), owner, directTarget, "approval-1")
	})

	testing.SetRealm(testing.NewUserRealm(approverB))
	approved := ApproveRequest(cross(cur), owner, directTarget, "approval-1")
	assertContains(t, approved, "\"status\":\"APPROVED\"")

	testing.SetRealm(testing.NewUserRealm(owner))
	executed := ConsumeApproved(cross(cur), "approval-1", owner, "vault.transfer", bob, 100*gnot)
	assertContains(t, executed, "\"status\":\"EXECUTED\"")
	expectAbort(t, "request is not approved", func() {
		ConsumeApproved(cross(cur), "approval-1", owner, "vault.transfer", bob, 100*gnot)
	})
}

func TestRejectAndApprovalExpiry(cur realm, t *testing.T) {
	resetState()
	owner := chain.PackageAddress("gno.land/r/test/owner")
	bob := chain.PackageAddress("gno.land/r/test/bob")
	approver := chain.PackageAddress("gno.land/r/test/approver")
	setNow(4000000, 40)
	testing.SetRealm(testing.NewUserRealm(owner))
	createPolicy(cur, owner, 1000*gnot, 0, 0, 0, "", "", vaultPath, 50*gnot, 1, approver.String())

	testing.SetRealm(testing.NewUserRealm(owner))
	AuthorizeAndReserve(cross(cur), "reject-1", owner, "vault.transfer", bob, 100*gnot, "test")
	testing.SetRealm(testing.NewUserRealm(approver))
	rejected := RejectRequest(cross(cur), owner, directTarget, "reject-1")
	assertContains(t, rejected, "\"status\":\"REJECTED\"")

	testing.SetRealm(testing.NewUserRealm(owner))
	AuthorizeAndReserve(cross(cur), "expire-1", owner, "vault.transfer", bob, 100*gnot, "test")
	setNow(4000000+approvalTTLSeconds+1, 41)
	testing.SetRealm(testing.NewUserRealm(approver))
	expired := ApproveRequest(cross(cur), owner, directTarget, "expire-1")
	assertContains(t, expired, "\"status\":\"EXPIRED\"")
}

func TestConsumeRechecksEmergencyPause(cur realm, t *testing.T) {
	resetState()
	owner := chain.PackageAddress("gno.land/r/test/owner")
	bob := chain.PackageAddress("gno.land/r/test/bob")
	approver := chain.PackageAddress("gno.land/r/test/approver")
	setNow(5000000, 50)
	testing.SetRealm(testing.NewUserRealm(owner))
	createPolicy(cur, owner, 1000*gnot, 0, 0, 0, "", "", vaultPath, 50*gnot, 1, approver.String())

	testing.SetRealm(testing.NewUserRealm(owner))
	AuthorizeAndReserve(cross(cur), "pause-consume", owner, "vault.transfer", bob, 100*gnot, "test")
	testing.SetRealm(testing.NewUserRealm(approver))
	ApproveRequest(cross(cur), owner, directTarget, "pause-consume")

	testing.SetRealm(testing.NewUserRealm(owner))
	SetEmergencyPause(cross(cur), true)
	blocked := ConsumeApproved(cross(cur), "pause-consume", owner, "vault.transfer", bob, 100*gnot)
	assertContains(t, blocked, "\"decision\":\"BLOCK\"")
	assertContains(t, blocked, "\"status\":\"APPROVED\"")
	SetEmergencyPause(cross(cur), false)
	executed := ConsumeApproved(cross(cur), "pause-consume", owner, "vault.transfer", bob, 100*gnot)
	assertContains(t, executed, "\"status\":\"EXECUTED\"")
}

func TestDuplicateRequestInvalidInputsAndUntrustedTarget(cur realm, t *testing.T) {
	resetState()
	owner := chain.PackageAddress("gno.land/r/test/owner")
	bob := chain.PackageAddress("gno.land/r/test/bob")
	attacker := chain.PackageAddress("gno.land/r/test/attacker")
	testing.SetRealm(testing.NewUserRealm(owner))
	createPolicy(cur, owner, 50*gnot, 0, 0, 0, "", "", vaultPath, 0, 0, "")

	testing.SetRealm(testing.NewUserRealm(owner))
	first := AuthorizeAndReserve(cross(cur), "dup-1", owner, "vault.transfer", bob, 10*gnot, "test")
	assertContains(t, first, "\"decision\":\"ALLOW\"")
	duplicate := AuthorizeAndReserve(cross(cur), "dup-1", owner, "vault.transfer", bob, 10*gnot, "test")
	assertContains(t, duplicate, "\"decision\":\"BLOCK\"")
	assertContains(t, duplicate, "duplicate request ID")

	invalidAmount := AuthorizeAndReserve(cross(cur), "bad-amount", owner, "vault.transfer", bob, -1, "test")
	assertContains(t, invalidAmount, "amount cannot be negative")
	invalidRecipient := AuthorizeAndReserve(cross(cur), "bad-recipient", owner, "vault.transfer", address("g1invalid"), 10*gnot, "test")
	assertContains(t, invalidRecipient, "recipient address is invalid")

	untrusted := EvaluateJSON(owner, "gno.land/r/test/evil", "vault.transfer", bob, 10*gnot)
	assertContains(t, untrusted, "\"decision\":\"BLOCK\"")
	assertContains(t, untrusted, "target realm is not trusted")

	testing.SetRealm(testing.NewUserRealm(attacker))
	expectAbort(t, "direct authorization owner must match caller", func() {
		AuthorizeAndReserve(cross(cur), "spoof-1", owner, "vault.transfer", bob, 10*gnot, "test")
	})
}

func TestInvalidPolicyConfiguration(cur realm, t *testing.T) {
	resetState()
	owner := chain.PackageAddress("gno.land/r/test/owner")
	approver := chain.PackageAddress("gno.land/r/test/approver")
	testing.SetRealm(testing.NewUserRealm(owner))

	expectAbort(t, "owner cannot be an approver", func() {
		CreatePolicy(cross(cur), "Bad", "", "", "vault.transfer", 0, 0, 0, 0, "", "", vaultPath, 10*gnot, 1, owner.String())
	})
	expectAbort(t, "not enough approvers", func() {
		CreatePolicy(cross(cur), "Bad", "", "", "vault.transfer", 0, 0, 0, 0, "", "", vaultPath, 10*gnot, 2, approver.String())
	})
	expectAbort(t, "invalid trusted target path", func() {
		CreatePolicy(cross(cur), "Bad", "", "", "vault.transfer", 0, 0, 0, 0, "", "", "not-a-realm", 0, 0, "")
	})
	expectAbort(t, "window seconds are required", func() {
		CreatePolicy(cross(cur), "Bad", "", "", "vault.transfer", 0, 10*gnot, 0, 0, "", "", vaultPath, 0, 0, "")
	})
}

func TestMarkExecutedStaleReservation(cur realm, t *testing.T) {
	resetState()
	owner := chain.PackageAddress("gno.land/r/test/owner")
	bob := chain.PackageAddress("gno.land/r/test/bob")
	setNow(6000000, 60)
	testing.SetRealm(testing.NewUserRealm(owner))
	createPolicy(cur, owner, 50*gnot, 0, 0, 0, "", "", vaultPath, 0, 0, "")

	testing.SetRealm(testing.NewUserRealm(owner))
	allowed := AuthorizeAndReserve(cross(cur), "stale-1", owner, "vault.transfer", bob, 10*gnot, "test")
	assertContains(t, allowed, "\"decision\":\"ALLOW\"")
	setNow(6000005, 61)
	testing.SetRealm(testing.NewUserRealm(owner))
	expectAbort(t, "allowed reservation is stale", func() {
		MarkExecuted(cross(cur), "stale-1", owner)
	})
}
