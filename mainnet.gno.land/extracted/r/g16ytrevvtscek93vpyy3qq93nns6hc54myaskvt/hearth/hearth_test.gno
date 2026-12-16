package hearth

import (
	"chain"
	"chain/banker"
	"testing"
)

var (
	testOwner     = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
	testGuardian  = address("g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh")
	testGuardian2 = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	testNewOwner  = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
)

func TestVaultCreationAndAuthorization(cur realm, t *testing.T) {
	resetTestState()
	testing.SetRealm(testing.NewUserRealm(testOwner))
	CreateVault(cross(cur))
	if !VaultExists(testOwner) || VaultOwner(testOwner) != testOwner {
		t.Fatal("vault was not created for its authenticated caller")
	}
	if rec := revive(func() { CreateVault(cross(cur)) }); rec == nil {
		t.Fatal("expected a second vault creation to fail")
	}

	testing.SetRealm(testing.NewUserRealm(testGuardian))
	if rec := revive(func() { SetThreshold(cross(cur), 0) }); rec == nil {
		t.Fatal("expected non-owner configuration to fail")
	}
	if RecoveryThreshold(testOwner) != 0 {
		t.Fatal("unauthorized caller changed the threshold")
	}
}

func TestGuardianManagementAndThresholdValidation(cur realm, t *testing.T) {
	resetTestState()
	createTestVault(cur)
	testing.SetRealm(testing.NewUserRealm(testOwner))

	if rec := revive(func() { AddGuardian(cross(cur), address("invalid")) }); rec == nil {
		t.Fatal("expected an invalid guardian address to fail")
	}
	if rec := revive(func() { AddGuardian(cross(cur), testOwner) }); rec == nil {
		t.Fatal("expected owner to be rejected as a guardian")
	}
	AddGuardian(cross(cur), testGuardian)
	if rec := revive(func() { AddGuardian(cross(cur), testGuardian) }); rec == nil {
		t.Fatal("expected duplicate guardian to fail")
	}
	if rec := revive(func() { SetThreshold(cross(cur), 2) }); rec == nil {
		t.Fatal("expected threshold above guardian count to fail")
	}
	SetThreshold(cross(cur), 1)
	AddGuardian(cross(cur), testGuardian2)
	if got := len(Guardians(testOwner)); got != 2 {
		t.Fatalf("guardian count: got %d, want 2", got)
	}
	SetThreshold(cross(cur), 2)
	if rec := revive(func() { RemoveGuardian(cross(cur), testGuardian) }); rec == nil {
		t.Fatal("expected removal below threshold to fail")
	}
	SetThreshold(cross(cur), 1)
	RemoveGuardian(cross(cur), testGuardian)
	if got := RecoveryThreshold(testOwner); got != 1 {
		t.Fatalf("threshold after guardian removal: got %d, want 1", got)
	}
	if got := len(Guardians(testOwner)); got != 1 {
		t.Fatalf("guardian count after removal: got %d, want 1", got)
	}
}

func TestDepositAndWithdrawActualUgnot(cur realm, t *testing.T) {
	resetTestState()
	createTestVault(cur)
	realmAddress := chain.PackageAddress("gno.land/r/g16ytrevvtscek93vpyy3qq93nns6hc54myaskvt/hearth")
	deposit := chain.NewCoins(chain.NewCoin(ugnotDenom, 5000))
	testing.IssueCoins(realmAddress, deposit)
	testing.SetOriginSend(deposit)
	testing.SetRealm(testing.NewUserRealm(testOwner))
	Deposit(cross(cur))

	if got := VaultBalance(testOwner); got != 5000 {
		t.Fatalf("vault balance after deposit: got %d, want 5000", got)
	}
	if got := banker.NewReadonlyBanker().GetCoin(realmAddress, ugnotDenom); got != 5000 {
		t.Fatalf("realm received balance: got %d, want 5000", got)
	}

	Withdraw(cross(cur), testOwner, 2000)
	if got := VaultBalance(testOwner); got != 3000 {
		t.Fatalf("vault balance after withdrawal: got %d, want 3000", got)
	}
	if got := banker.NewReadonlyBanker().GetCoin(testOwner, ugnotDenom); got != 2000 {
		t.Fatalf("owner received withdrawal: got %d, want 2000", got)
	}

	if rec := revive(func() { Withdraw(cross(cur), testOwner, 3001) }); rec == nil {
		t.Fatal("expected withdrawal above balance to fail")
	}
	if got := VaultBalance(testOwner); got != 3000 {
		t.Fatalf("failed withdrawal changed balance: got %d, want 3000", got)
	}
}

func TestDepositRejectsNonUgnot(cur realm, t *testing.T) {
	resetTestState()
	createTestVault(cur)
	testing.SetRealm(testing.NewUserRealm(testOwner))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("other", 1)))
	if rec := revive(func() { Deposit(cross(cur)) }); rec == nil {
		t.Fatal("expected non-ugnot deposit to fail")
	}
	if got := VaultBalance(testOwner); got != 0 {
		t.Fatalf("invalid deposit changed balance: got %d, want 0", got)
	}
}

func TestRecoveryApprovalsDelayAndOwnershipTransfer(cur realm, t *testing.T) {
	resetTestState()
	configureTestRecovery(cur, 2)

	testing.SetRealm(testing.NewUserRealm(testOwner))
	if rec := revive(func() { InitiateRecovery(cross(cur), testOwner, testNewOwner) }); rec == nil {
		t.Fatal("expected non-guardian recovery initiation to fail")
	}
	testing.SetRealm(testing.NewUserRealm(testGuardian))
	if rec := revive(func() { InitiateRecovery(cross(cur), testOwner, address("invalid")) }); rec == nil {
		t.Fatal("expected invalid recovery address to fail")
	}
	requestID := InitiateRecovery(cross(cur), testOwner, testNewOwner)
	testing.SetHeight(500)
	if rec := revive(func() { ApproveRecovery(cross(cur), testOwner, requestID, testNewOwner) }); rec == nil {
		t.Fatal("expected duplicate guardian approval to fail")
	}
	if rec := revive(func() { CompleteRecovery(cross(cur), testOwner) }); rec == nil {
		t.Fatal("expected recovery below threshold to be incomplete")
	}
	if _, gotID, got, _, canComplete, locked, _, cooldown := RecoveryStatus(testOwner); gotID != requestID || got != 1 || canComplete || locked || cooldown {
		t.Fatalf("first approval status: count %d, canComplete %t, locked %t", got, canComplete, locked)
	}

	testing.SetHeight(510)
	testing.SetRealm(testing.NewUserRealm(testGuardian2))
	ApproveRecovery(cross(cur), testOwner, requestID, testNewOwner)
	testing.SetRealm(testing.NewUserRealm(testOwner))
	if _, gotID, got, newOwner, canComplete, locked, _, cooldown := RecoveryStatus(testOwner); gotID != requestID || got != 2 || newOwner != testNewOwner || canComplete || !locked || cooldown {
		t.Fatalf("threshold status: count %d, new owner %s, canComplete %t, locked %t", got, newOwner, canComplete, locked)
	}
	if rec := revive(func() { SetThreshold(cross(cur), 1) }); rec == nil {
		t.Fatal("expected approved recovery to block guardian configuration changes")
	}
	if RecoveryThreshold(testOwner) != 2 {
		t.Fatal("owner changed threshold to bypass approved recovery")
	}
	testing.SetHeight(609)
	if rec := revive(func() { CompleteRecovery(cross(cur), testOwner) }); rec == nil {
		t.Fatal("expected completion before the waiting period to fail")
	}
	testing.SetHeight(610)
	testing.SetRealm(testing.NewUserRealm(testNewOwner))
	CompleteRecovery(cross(cur), testOwner)
	if VaultOwner(testNewOwner) != testNewOwner || VaultExists(testOwner) {
		t.Fatal("recovery did not transfer vault ownership")
	}
}

func TestRecoveryCancellationAndUnauthorizedApproval(cur realm, t *testing.T) {
	resetTestState()
	configureTestRecovery(cur, 1)
	testing.SetRealm(testing.NewUserRealm(testGuardian))
	requestID := InitiateRecovery(cross(cur), testOwner, testNewOwner)

	realmAddress := chain.PackageAddress("gno.land/r/g16ytrevvtscek93vpyy3qq93nns6hc54myaskvt/hearth")
	testing.IssueCoins(realmAddress, chain.NewCoins(chain.NewCoin(ugnotDenom, 10)))
	getVault(testOwner).Balance = 10
	testing.SetRealm(testing.NewUserRealm(testOwner))
	if rec := revive(func() { Withdraw(cross(cur), testOwner, 10) }); rec == nil {
		t.Fatal("expected withdrawals to be blocked after recovery threshold")
	}
	if got := VaultBalance(testOwner); got != 10 {
		t.Fatalf("blocked withdrawal changed balance: got %d, want 10", got)
	}
	testing.SetRealm(testing.NewUserRealm(testNewOwner))
	if rec := revive(func() { ApproveRecovery(cross(cur), testOwner, requestID, testNewOwner) }); rec == nil {
		t.Fatal("expected unregistered guardian approval to fail")
	}
	testing.SetRealm(testing.NewUserRealm(testOwner))
	CancelRecovery(cross(cur))
	testing.SetRealm(testing.NewUserRealm(testGuardian))
	if rec := revive(func() { InitiateRecovery(cross(cur), testOwner, testNewOwner) }); rec == nil {
		t.Fatal("expected new requests to wait through the cancellation cooldown")
	}
	testing.SetRealm(testing.NewUserRealm(testOwner))
	Withdraw(cross(cur), testOwner, 10)
	if got := VaultBalance(testOwner); got != 0 {
		t.Fatalf("withdrawal after cancellation left balance %d, want 0", got)
	}

	pending, _, count, _, canComplete, locked, expired, cooldown := RecoveryStatus(testOwner)
	if pending || count != 0 || canComplete || locked || expired || !cooldown {
		t.Fatal("recovery cancellation did not clear the pending request")
	}
	if rec := revive(func() { CompleteRecovery(cross(cur), testOwner) }); rec == nil {
		t.Fatal("expected completion after cancellation to fail")
	}
}

func TestRecoveryDestinationChangeResetsApprovals(cur realm, t *testing.T) {
	resetTestState()
	configureTestRecovery(cur, 2)

	testing.SetRealm(testing.NewUserRealm(testGuardian))
	firstRequestID := InitiateRecovery(cross(cur), testOwner, testNewOwner)
	testing.SetRealm(testing.NewUserRealm(testGuardian2))
	if rec := revive(func() { ApproveRecovery(cross(cur), testOwner, firstRequestID, testGuardian) }); rec == nil {
		t.Fatal("expected approval for a different destination to fail")
	}
	secondRequestID := InitiateRecovery(cross(cur), testOwner, testGuardian)
	if secondRequestID == firstRequestID {
		t.Fatal("new proposal reused a recovery request ID")
	}
	if _, gotID, got, target, _, _, _, _ := RecoveryStatus(testOwner); gotID != secondRequestID || got != 1 || target != testGuardian {
		t.Fatalf("replacement request retained old approvals: count %d, target %s", got, target)
	}
	testing.SetRealm(testing.NewUserRealm(testGuardian))
	if rec := revive(func() { ApproveRecovery(cross(cur), testOwner, firstRequestID, testGuardian) }); rec == nil {
		t.Fatal("expected stale request ID to be rejected")
	}
	ApproveRecovery(cross(cur), testOwner, secondRequestID, testGuardian)
	if _, gotID, got, target, _, locked, _, cooldown := RecoveryStatus(testOwner); gotID != secondRequestID || got != 2 || target != testGuardian || !locked || cooldown {
		t.Fatalf("new destination approvals: count %d, target %s, locked %t", got, target, locked)
	}
	testing.SetRealm(testing.NewUserRealm(testGuardian2))
	if rec := revive(func() { InitiateRecovery(cross(cur), testOwner, testNewOwner) }); rec == nil {
		t.Fatal("expected an approved recovery request to resist replacement")
	}
	if _, gotID, got, target, _, _, _, _ := RecoveryStatus(testOwner); gotID != secondRequestID || got != 2 || target != testGuardian {
		t.Fatalf("approved recovery changed after replacement attempt: count %d, target %s", got, target)
	}
}

func TestRecoveryTimeoutReleasesWithdrawals(cur realm, t *testing.T) {
	resetTestState()
	configureTestRecovery(cur, 2)
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(testGuardian))
	requestID := InitiateRecovery(cross(cur), testOwner, testNewOwner)
	testing.SetHeight(200)
	testing.SetRealm(testing.NewUserRealm(testGuardian2))
	ApproveRecovery(cross(cur), testOwner, requestID, testNewOwner)

	realmAddress := chain.PackageAddress("gno.land/r/g16ytrevvtscek93vpyy3qq93nns6hc54myaskvt/hearth")
	testing.IssueCoins(realmAddress, chain.NewCoins(chain.NewCoin(ugnotDenom, 100)))
	getVault(testOwner).Balance = 100
	testing.SetRealm(testing.NewUserRealm(testOwner))
	testing.SetHeight(699)
	if rec := revive(func() { Withdraw(cross(cur), testOwner, 1) }); rec == nil {
		t.Fatal("expected outgoing transfers to remain locked before timeout")
	}
	testing.SetHeight(700)
	pending, _, count, _, canComplete, locked, expired, cooldown := RecoveryStatus(testOwner)
	if pending || count != 2 || canComplete || locked || !expired || !cooldown {
		t.Fatalf("timeout status: pending %t, approvals %d, canComplete %t, locked %t, expired %t, cooldown %t",
			pending, count, canComplete, locked, expired, cooldown)
	}
	if rec := revive(func() { CompleteRecovery(cross(cur), testOwner) }); rec == nil {
		t.Fatal("expected expired recovery to be uncompletable")
	}
	Withdraw(cross(cur), testOwner, 1)

	testing.SetHeight(799)
	testing.SetRealm(testing.NewUserRealm(testGuardian))
	if rec := revive(func() { InitiateRecovery(cross(cur), testOwner, testNewOwner) }); rec == nil {
		t.Fatal("expected retry during recovery cooldown to fail")
	}
	testing.SetHeight(800)
	InitiateRecovery(cross(cur), testOwner, testNewOwner)
}

func TestRecoveryRejectsExistingVaultOwner(cur realm, t *testing.T) {
	resetTestState()
	createTestVault(cur)
	testing.SetRealm(testing.NewUserRealm(testNewOwner))
	CreateVault(cross(cur))

	testing.SetRealm(testing.NewUserRealm(testOwner))
	AddGuardian(cross(cur), testGuardian)
	SetThreshold(cross(cur), 1)
	testing.SetRealm(testing.NewUserRealm(testGuardian))
	if rec := revive(func() { InitiateRecovery(cross(cur), testOwner, testNewOwner) }); rec == nil {
		t.Fatal("expected recovery to an address with an existing vault to fail")
	}
}

func TestRenderAndSmokeCounter(cur realm, t *testing.T) {
	resetTestState()
	counter = 42
	if got := Ping(cross(cur)); got != 42 {
		t.Fatalf("Ping: got %d, want 42", got)
	}
	if got := Increment(cross(cur)); got != 43 {
		t.Fatalf("Increment: got %d, want 43", got)
	}
	if got := Render(""); got != "43" {
		t.Fatalf("Render: got %q, want %q", got, "43")
	}
}

func createTestVault(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testOwner))
	CreateVault(cross(cur))
}

func configureTestRecovery(cur realm, threshold int) {
	createTestVault(cur)
	AddGuardian(cross(cur), testGuardian)
	AddGuardian(cross(cur), testGuardian2)
	SetThreshold(cross(cur), threshold)
}

func resetTestState() {
	vaults = map[address]*Vault{}
	counter = 0
	testing.SetHeight(0)
}
