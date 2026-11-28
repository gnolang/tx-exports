package kilnswitch_v2

import (
	"strings"
	"testing"
)

func TestAdminAndGuardianPermissions(cur realm, t *testing.T) {
	admin := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	guardian := address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	stranger := address("g1w4ek2u33ta047h6lta047h6lta047h6l9huzya")

	// 1. Admin registers a project and enables a flag
	testing.SetRealm(testing.NewUserRealm(admin))
	RegisterProject(cross(cur), "vault_v1", "Savings Vault", "Non-custodial household vault")
	SetFlag(cross(cur), "vault_v1", "withdrawals", true, 100, "Normal operation")

	if !IsActive("vault_v1", "withdrawals") {
		t.Fatal("expected withdrawals to be active")
	}

	// 2. Admin assigns a Guardian
	AddGuardian(cross(cur), "vault_v1", guardian)

	// 3. Guardian trips the circuit breaker in an emergency
	testing.SetRealm(testing.NewUserRealm(guardian))
	TripBreaker(cross(cur), "vault_v1", "withdrawals", "Suspicious price spike")

	if IsActive("vault_v1", "withdrawals") {
		t.Fatal("expected withdrawals to be tripped by guardian")
	}

	// 4. Guardian tries to re-enable the flag -> MUST PANIC (caught via Gno's built-in revive)
	if r := revive(func() {
		SetFlag(cross(cur), "vault_v1", "withdrawals", true, 100, "Trying to unpause")
	}); r == nil {
		t.Fatal("expected panic when guardian tries to unpause flag")
	}

	// 5. Stranger tries to trip another flag -> MUST PANIC
	testing.SetRealm(testing.NewUserRealm(stranger))
	if r := revive(func() {
		TripBreaker(cross(cur), "vault_v1", "withdrawals", "Malicious pause")
	}); r == nil {
		t.Fatal("expected panic when stranger tries to trip flag")
	}

	// 6. Admin restores normal operation
	testing.SetRealm(testing.NewUserRealm(admin))
	SetFlag(cross(cur), "vault_v1", "withdrawals", true, 100, "Issue resolved")
	if !IsActive("vault_v1", "withdrawals") {
		t.Fatal("expected admin to restore flag")
	}
}

func TestRenderDashboard(t *testing.T) {
	home := Render("")
	if !strings.Contains(home, "KilnSwitch") || !strings.Contains(home, "vault_v1") {
		t.Fatalf("unexpected home render output:\n%s", home)
	}

	detail := Render("vault_v1")
	if !strings.Contains(detail, "Savings Vault") || !strings.Contains(detail, "On-Chain Toggle Audit Log") && strings.Contains(detail, "TRIP") {
		t.Fatalf("unexpected detail render output:\n%s", detail)
	}
}
