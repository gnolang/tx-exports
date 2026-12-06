package vault

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

var (
	relayerAddr = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	bobAddr     = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
)

func vaultAddr() address {
	return chain.PackageAddress("gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/signet/vault")
}

func TestEndToEndPasskeyAccountTransferSessionAndRecovery(cur realm, t *testing.T) {
	resetVault()
	vAddr := vaultAddr()

	ecPub := "047c4322c14db19577b42e8698f8cc645a32143d5cf56347b3a0f32bb75af444b31cc597ce961b264d9daa6d03b1721296d9e1046abc6b588d2ff44dc65dcfcaf0"
	sessPub := "97cce3fe687730610d3997f80ea90f952eb93a42090a3f50603d5be3f4feac02"

	// 1. Relayer creates Alice's NIST P-256 Passkey Smart Account with 5 GNOT initial deposit
	testing.IssueCoins(relayerAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 5000000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 5000000)))
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(relayerAddr, vAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 5000000)))

	CreateAccount(cross(cur), "alice", "signet.gno.land", "https://signet.gno.land", -7, ecPub, true)

	if accounts["alice"].BalanceUgnot != 5000000 {
		t.Fatalf("expected 5000000 balance, got %d", accounts["alice"].BalanceUgnot)
	}

	// 2. Relayer submits Alice's hardware P-256 WebAuthn assertion to transfer 1 GNOT to Bob
	bobBefore := b.GetCoin(bobAddr, DefaultDenom)
	ExecuteTransfer(
		cross(cur),
		"alice",
		bobAddr.String(),
		1000000,
		"coffee",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"p3q4WOH1JcJxLIxTyn5GD54WHhVRclZMRvLK36dmGn8","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304402205294ac880a5bf731ac32a3fd1c63d5a1c823b0ee5ec5a8c191f232f620324e96022057df850ab8f6906295a6fd41ad8a3bdb4281ced68a76b643946337075502582e",
	)
	if b.GetCoin(bobAddr, DefaultDenom)-bobBefore != 1000000 {
		t.Fatalf("Passkey transfer did not arrive in Bob's wallet")
	}
	if accounts["alice"].Nonce != 1 || accounts["alice"].LastSignCount != 1 {
		t.Fatalf("nonce or signCount not incremented")
	}

	// 3. Alice authorizes a scoped Ed25519 Session Key via P-256 Passkey
	AddSessionKey(
		cross(cur),
		"alice",
		"agent1",
		sessPub,
		500000,
		1000000,
		999999,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000002",
		`{"type":"webauthn.get","challenge":"YSMDf3WqtrtzVilYTJ1tfynU2_vX6bU16PRWZUhkfSk","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304602210095d96622387e44be0d48f016e242b44c79eb42d807de72fe82f382dee6f8e6fe022100bc8127ac09162e89ecc47e20f3d8cf4e32a9bf45072ffa930fc7cf3513d7a4ab",
	)

	// 4. Fast Ed25519 Session Transfer (0.25 GNOT to Bob)
	ExecuteSessionTransfer(
		cross(cur),
		"alice",
		"agent1",
		bobAddr.String(),
		250000,
		"api-call",
		"f6415b7308f2d2089f984e5be73e62f831dd89839b0f44204f498655f760b448b003596cd2120f0040ccdcce07fbe075cab09d12d42888520d67ef2c54c43704",
	)
	if b.GetCoin(bobAddr, DefaultDenom)-bobBefore != 1250000 {
		t.Fatalf("session transfer did not arrive")
	}
	if accounts["alice"].BalanceUgnot != 3750000 {
		t.Fatalf("vault balance mismatch: %d", accounts["alice"].BalanceUgnot)
	}

	// 5. Configure 2 guardians via P-256 Passkey & execute 2-of-2 social key rotation
	ConfigureGuardians(
		cross(cur),
		"alice",
		relayerAddr.String()+","+bobAddr.String(),
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000003",
		`{"type":"webauthn.get","challenge":"8YlrMTrAhM-ozgzDv3TGcekLAfcsIFIebqC5b1EdaK4","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3044022046aec48ce4009d937763af27e4255c60f0fa1b83e73502c9fc9309087a09c4380220585f9ad47f98cd2e65b255e14b0f5619f76843cb7a8640dae97f4596b054b8ba",
	)

	// Guardian 1 votes (1/2 -> not rotated yet)
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	if ApproveRecovery(cross(cur), "alice", -8, sessPub) {
		t.Fatalf("1/2 guardian vote should not rotate key yet")
	}
	// Guardian 2 votes (2/2 -> rotates key!)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	if !ApproveRecovery(cross(cur), "alice", -8, sessPub) {
		t.Fatalf("2/2 guardian vote should rotate key")
	}
	if accounts["alice"].Alg != -8 || accounts["alice"].PubKeyHex != sessPub {
		t.Fatalf("key rotation did not update account")
	}

	// 6. Verify JSON & Render endpoints
	if !strings.Contains(GetStatsJSON(), `"transactions":2`) {
		t.Fatalf("unexpected stats JSON: %s", GetStatsJSON())
	}
	if !strings.Contains(GetAccountJSON("alice"), `"guardianCount":2`) {
		t.Fatalf("unexpected account JSON: %s", GetAccountJSON("alice"))
	}
	if !strings.Contains(Render(""), "Signet: Native Passkey Smart Accounts") || !strings.Contains(Render("alice"), "KeyRotated") {
		t.Fatalf("Render output missing expected data")
	}
}
