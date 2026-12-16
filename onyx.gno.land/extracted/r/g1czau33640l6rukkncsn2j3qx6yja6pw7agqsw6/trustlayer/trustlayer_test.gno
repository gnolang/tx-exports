package trustlayer

import (
	"strconv"
	"testing"
)

// TestCategoryWeights verifies the transparent protocol weights.
func TestCategoryWeights(t *testing.T) {
	expected := map[string]int{
		"project":     10,
		"opensource":  15,
		"community":    8,
		"achievement": 12,
		"mentorship":   5,
	}
	for _, category := range categoryOrder {
		if CategoryPoints(category) != expected[category] {
			t.Fatalf("unexpected weight for %s: got %d", category, CategoryPoints(category))
		}
	}
	if CategoryPoints("unknown") != 0 {
		t.Fatal("unknown categories must have zero weight")
	}
}

// TestUsernameValidation checks the shared username policy.
func TestUsernameValidation(t *testing.T) {
	valid := []string{"mira", "dario.voss", "ada-mensah", "user_01"}
	for _, username := range valid {
		if !validUsername(username) {
			t.Fatalf("expected %q to be valid", username)
		}
	}
	invalid := []string{"ab", "", "has space", "slash/name", stringsRepeat("x", 25)}
	for _, username := range invalid {
		if validUsername(username) {
			t.Fatalf("expected %q to be invalid", username)
		}
	}
}

// TestAttestationIDsAreUnique checks that repeated issuance cannot collide.
func TestAttestationIDsAreUnique(t *testing.T) {
	issuer := address("g1u7y4z5gq6z5gq6z5gq6z5gq6z5gq6z5gq6z5gq")
	recipient := address("g1abcdefghijklmnopqrstuvwxyz234567abcdefg")
	seen := make(map[string]bool)
	for i := 0; i < 25; i++ {
		id := newAttestationID(issuer, recipient, "Contribution "+strconv.Itoa(i), 1700000000)
		if seen[id] {
			t.Fatalf("duplicate attestation id: %s", id)
		}
		seen[id] = true
	}
}

// TestReputationExcludesRevoked verifies that only active records count.
func TestReputationExcludesRevoked(t *testing.T) {
	recipient := "g1abcdefghijklmnopqrstuvwxyz234567abcdefg"
	attestations["test_active"] = &Attestation{
		ID:        "att_test_active",
		Recipient: recipient,
		Category:  "opensource",
		Status:    StatusActive,
		Points:    15,
	}
	attestations["test_revoked"] = &Attestation{
		ID:        "att_test_revoked",
		Recipient: recipient,
		Category:  "project",
		Status:    StatusRevoked,
		Points:    10,
	}
	attestationIDs = append(attestationIDs, "test_active", "test_revoked")

	if got := ReputationOf(recipient); got != 15 {
		t.Fatalf("expected 15 points, got %d", got)
	}
	breakdown := BreakdownOf(recipient)
	if breakdown["opensource"] != 15 {
		t.Fatalf("expected open-source breakdown of 15, got %d", breakdown["opensource"])
	}
	if breakdown["project"] != 0 {
		t.Fatalf("revoked records must not contribute, got %d", breakdown["project"])
	}
}

// TestFullLifecycle exercises registration, profile rename, issuer authorization,
// issuance, JSON projections, gnoweb rendering, and revocation through crossing calls.
func TestFullLifecycle(cur realm, t *testing.T) {
	adminAddr := address("g1czau33640l6rukkncsn2j3qx6yja6pw7agqsw6")
	issuerAddr := address("g1l8x45fsm9xml040gze094p04crh4hcxrk06yct")
	recipientAddr := address("g1fn6fz80eltpz8v054y3e468uz4llpgqx9w2x2m")

	if AdminAddress() != adminAddr.String() {
		t.Fatalf("unexpected admin address: %s", AdminAddress())
	}

	// Register and rename profile (verifies old username is released).
	testing.SetRealm(testing.NewUserRealm(recipientAddr))
	RegisterProfile(cross(cur), "alice", "Protocol engineer building verifiable apps.", "Gno,React", "Ibadan")
	if p := ProfileByUsername("alice"); p == nil || p.Address != recipientAddr.String() {
		t.Fatalf("expected profile for alice, got %v", p)
	}

	testing.SetRealm(testing.NewUserRealm(recipientAddr))
	UpdateProfile(cross(cur), "alice.dev", "Updated bio for protocol engineer.", "Gno,TypeScript", "Lagos")
	if p := ProfileByUsername("alice"); p != nil {
		t.Fatalf("old username should be released after rename, got %v", p)
	}
	if p := ProfileByUsername("alice.dev"); p == nil || p.Address != recipientAddr.String() {
		t.Fatalf("expected profile for alice.dev, got %v", p)
	}

	// Authorize issuer as admin.
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	AuthorizeIssuer(cross(cur), issuerAddr.String())
	if !IsIssuer(issuerAddr.String()) {
		t.Fatal("expected issuer to be authorized")
	}

	// Issue attestation as authorized issuer.
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	attID := IssueAttestation(
		cross(cur),
		recipientAddr.String(),
		"Shipped TrustLayer explorer",
		"Built and deployed the TrustLayer explorer with full verification support.",
		"project",
		"https://gno.land",
	)
	if attID == "" {
		t.Fatal("expected non-empty attestation ID")
	}
	if got := ReputationOf(recipientAddr.String()); got != 10 {
		t.Fatalf("expected 10 points after project attestation, got %d", got)
	}

	// Check JSON exports and gnoweb Render.
	if ProfilesJSON() == "" || AttestationsJSON() == "" || IssuersJSON() == "" {
		t.Fatal("expected non-empty JSON exports")
	}
	if home := Render(""); home == "" {
		t.Fatal("expected non-empty Render output")
	}
	if prof := Render("profile/" + recipientAddr.String()); prof == "" {
		t.Fatal("expected non-empty profile Render output")
	}
	if att := Render("attestation/" + attID); att == "" {
		t.Fatal("expected non-empty attestation Render output")
	}

	// Revoke attestation as original issuer and confirm score returns to zero.
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	RevokeAttestation(cross(cur), attID)
	if got := ReputationOf(recipientAddr.String()); got != 0 {
		t.Fatalf("expected 0 points after revocation, got %d", got)
	}
	rec := AttestationOf(attID)
	if rec == nil || rec.Status != StatusRevoked || rec.RevokedBy != issuerAddr.String() {
		t.Fatalf("expected revoked record attributed to issuer, got %v", rec)
	}
}

func stringsRepeat(s string, count int) string {
	out := ""
	for i := 0; i < count; i++ {
		out += s
	}
	return out
}
