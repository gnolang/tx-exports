package idox_creds

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func tryTransfer(cur realm, from, to address, tokenID uint64) bool {
	return revive(func() {
		TransferFrom(cross(cur), from, to, tokenID)
	}) != nil
}

func TestSoulboundLifecycleAndGuards(cur realm, t *testing.T) {
	contractor := testutils.TestAddress("contractor")
	inspector := testutils.TestAddress("inspector")
	other := testutils.TestAddress("other")

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	gcID := MintCredential(
		cross(cur),
		contractor,
		RoleContractor,
		"gc_license",
		"US-FL-ALACHUA",
		100,
		"sha256:dossier123",
		"cred-lookup",
		"sha256:bio-attest-1",
	)

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	inspID := MintCredential(
		cross(cur),
		inspector,
		RoleInspector,
		"inspector_building",
		"US-FL-ALACHUA",
		500,
		"sha256:county-badge-42",
		"",
		"sha256:bio-attest-2",
	)

	if !HasActiveCredential(contractor, "gc_license", "US-FL-ALACHUA") {
		t.Fatalf("expected active gc_license for contractor")
	}
	if !IsActiveInspector(inspector, "inspector_building", "US-FL-ALACHUA") {
		t.Fatalf("expected active inspector_building for inspector")
	}
	if IsActiveInspector(contractor, "gc_license", "US-FL-ALACHUA") {
		t.Fatalf("contractor must not pass IsActiveInspector")
	}

	// Non-transferable soulbound check.
	testing.SetRealm(testing.NewUserRealm(contractor))
	if !tryTransfer(cur, contractor, other, gcID) {
		t.Fatalf("expected soulbound transfer panic")
	}

	// Expiration check.
	testing.SkipHeights(150)
	if HasActiveCredential(contractor, "gc_license", "US-FL-ALACHUA") {
		t.Fatalf("expected gc_license to be expired")
	}

	// Renewal restores active status.
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	RenewCredential(cross(cur), gcID, 200, "sha256:dossier-renewed")
	if !HasActiveCredential(contractor, "gc_license", "US-FL-ALACHUA") {
		t.Fatalf("expected renewed gc_license to be active")
	}

	// Revocation fails closed.
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	RevokeCredential(cross(cur), inspID, "retired")
	if IsActiveInspector(inspector, "inspector_building", "US-FL-ALACHUA") {
		t.Fatalf("expected revoked inspector credential to fail")
	}

	rendered := Render("")
	if !strings.Contains(rendered, "gc_license") || !strings.Contains(rendered, "REVOKED") {
		t.Fatalf("unexpected Render() output:\n%s", rendered)
	}
}
