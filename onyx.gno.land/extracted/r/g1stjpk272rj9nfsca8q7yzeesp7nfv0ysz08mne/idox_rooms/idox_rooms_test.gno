package idox_rooms

import (
	"strings"
	"testing"

	"gno.land/r/g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne/idox_creds"
)

func mustPanic(t *testing.T, fn func()) {
	t.Helper()
	if revive(fn) == nil {
		t.Fatal("expected panic, got nil")
	}
}

func TestRenderUnknownRoomJSON(t *testing.T) {
	got := Render("json/room/missing-room")
	want := `{"error":"room not found"}`
	if got != want {
		t.Fatalf("expected %s, got %s", want, got)
	}
}

func TestSoulboundRoomLifecycle(cur realm, t *testing.T) {
	credsAdmin := address("g1797e07mfhg09yghg9ktwwufcq9z8dcgzz03p6g")
	alice := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")

	// 1. Mint soulbound credential for Alice as idox_creds admin
	testing.SetRealm(testing.NewUserRealm(credsAdmin))
	tokID := idox_creds.MintCredential(
		cross(cur), alice, "contractor", "MASTER_ELEC", "FL", 1000, "QmDossier", "slug", "bio",
	)

	// 2. Switch to Alice and test PUBLIC_BOARD + PRIVATE_VAULT
	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterEncryptionKey(cross(cur), "age1alicepubkey", "MASTER_ELEC", "FL")
	CreateRoom(cross(cur), "board-1", uint8(ModePublicBoard), "MASTER_ELEC", "FL", "")
	PostPublic(cross(cur), "board-1", "Panel rough-in ready for inspection")

	if !strings.Contains(Render("json/room/board-1"), "Panel rough-in ready") {
		t.Fatal("expected public post in JSON render")
	}

	CreateRoom(cross(cur), "vault-42", uint8(ModePrivateVault), "MASTER_ELEC", "FL", "42")
	SetWrappedKey(cross(cur), "vault-42", alice, "enc_room_key_for_alice")
	SyncEncryptedHead(cross(cur), "vault-42", "QmEncryptedHead1")

	if !strings.Contains(Render("json/room/vault-42"), "QmEncryptedHead1") {
		t.Fatal("expected encrypted head CID in JSON render")
	}
	if !CanAccess("vault-42", alice) {
		t.Fatal("expected Alice to have access while credential is active")
	}

	// 3. Switch back to idox_creds admin and revoke Alice's credential
	testing.SetRealm(testing.NewUserRealm(credsAdmin))
	idox_creds.RevokeCredential(cross(cur), tokID, "license expired")

	// 4. Verify Alice immediately loses access and writes panic
	testing.SetRealm(testing.NewUserRealm(alice))
	if CanAccess("board-1", alice) {
		t.Fatal("expected Alice access to be revoked immediately")
	}

	mustPanic(t, func() {
		PostPublic(cross(cur), "board-1", "should fail after revocation")
	})
	mustPanic(t, func() {
		SyncEncryptedHead(cross(cur), "vault-42", "QmShouldFail")
	})
}
