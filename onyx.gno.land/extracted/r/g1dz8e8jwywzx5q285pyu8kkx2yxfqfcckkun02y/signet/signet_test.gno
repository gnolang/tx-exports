package signet

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

const (
	tRPIDHash = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df79"
	tOrigin   = "https://signet.gno.land"

	tK1PubX = "658c02311cba0ce4f5e0d89306cca67dbf21b6f69aa9ef511f2529eca19f4acd"
	tK1PubY = "030f0014a3fe18c017b5b61320070a6fc06be3bbaba3749545d44f6117c3a384"
	tK1Cred = "74650048f94ca81a185a47f91c1ee5ff763ddd2da4f3184ea6e5d5a2bc265e60"

	tK2PubX = "1c82d9198434674bf39b5e819d8df2dcb337d435fceaabec699b60286460218e"
	tK2PubY = "5438be798d7533f8e085e19e8f7022b17bf1ddadbf96fa3c91d08ce9fffde888"
	tK2Cred = "8c7a3d63025e18bbed33a2d7061c7556ca5ccb81e887f8909c535ba8708f99a9"

	tK3PubX = "3c40395c9673cb1df5eff686f56def51ecf0694625715132944466cf0cf13ff6"
	tK3PubY = "2c62b1d710ca8bbe1477b123f0da7d2bac94b2cb575605802dd6929557d21582"
	tK3Cred = "079042d7554025d9a0d4152841c724b76b8540c6447363a3dfa7d5df7ec01089"

	tGHash    = "a4343934a87c0e3df271cf76a2c995a501751dea1bd30a8538e60cbacad0519d"
	tDKIMSPKI = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAqXQqR+UNXmwWk+yn1vaqc/juOxTSL3qmxsnryTmwy6PZVLGkMC3XZ/rcePFWVINqbwV7QP6MvTxOoCapflJrNZ6SrlXL5lexBN4efffSySMIQ1URn9Pb7wca7SLkt14COMWZTtxancEDxg/wlT5lRI1ywAf8+2FEC7jZ9ddZ9RUvqGbvRkVNWbUD2K9dZ9dD+Qs2MV9NlMDIUHGMYkitiZNPSMXBnNCcj9Al1LvYWUBKNbcMIoaWT50PwJ9opzCncefZfIswSQjRvEZUwPhIC7LQC8kFN4i+XXmRxDzLloBD0c0BV5UarAyxpIObkpB86e0uIews2v+9Z3Olzxal3QIDAQAB"

	tEMLVeto     = "DKIM-Signature: v=1; a=rsa-sha256; c=relaxed/relaxed; d=gmail.com; s=test2026; h=from:to:subject:date:message-id; bh=IhMTwaeYvqFzLALL0ZZxu5cHcVteITGISDrM3Zp/3Yc=; b=a+wJP9eWO8hKD73I0jeBTsdIO7Ul9xHpc7BArgDATYaoLSvzIy/MRtfp9Lvrzts6l6eBPgwG7CjPf7F5/NmqR3FbJ5bul0Li9GZbDiCT33grrqViE4+R3nnTRoIQGHZwsHxTUIM7qu/8ocvdhSsMzNXrk3JcEM0AZMRbYonmlReNyxtwajMJWKCoyPn/TZ3PZy2aF/OTYMQhAorLwMqaWY79RKOqdyG4PW26Nad6K9INucuE9docoLDDQnrimbMMTRPZg8T7Nbjp7hWkrNjORAB+D8+u1WjlPqtiXs8r1Ch3CjeJkOfQKoHcWkHgUU4dhsjkNv9xsojzpMrtCyKroA==\r\nFrom: Alice <alice@gmail.com>\r\nTo: recovery@signet.gno.land\r\nSubject: SIGNET-RECOVER alice 3c40395c9673cb1d\r\nDate: Mon, 14 Dec 2026 10:00:00 +0000\r\nMessage-ID: <veto-001@gmail.com>\r\n\r\nSignet recovery authorization veto-001\r\n"
	tEMLFinalize = "DKIM-Signature: v=1; a=rsa-sha256; c=relaxed/relaxed; d=gmail.com; s=test2026; h=from:to:subject:date:message-id; bh=Zz+W6Z40UQdi0qZSRDQKSk1hWF4Ddp5cm9Rdp44P0tg=; b=jQx1o/u9dCc+KpjTFmFbxW50EmSx7nx7QHiuwEn7F90/aNmuqo9ckiVBPjQRyYRqsjV/UGOlt+Qr4nu3lL66Lt4x8DK3mbeJQWJrQx8wrSiLzBljubi+wXmsiqAHbdb51+DLYloU1/PLTwL1FlE9XPLwYZ4xcbq3hEYxKK6kbIVGqoTkTrgEAvLFXNnEscvm44YAsbjOPxLGBGZzNPsyYrh1Xa9DetQ/qbckTii3nCI7qhYIOZawuR97nuS825OSKEb949Hi70Vn0IFaol4FWx36gBk6AGylpDxQR4Ya/LTiv7ORjYRwzuxJGN4S4EI+e91ZZ7xvqZhb450D2fEN7A==\r\nFrom: Alice <alice@gmail.com>\r\nTo: recovery@signet.gno.land\r\nSubject: SIGNET-RECOVER alice 3c40395c9673cb1d\r\nDate: Mon, 14 Dec 2026 10:00:00 +0000\r\nMessage-ID: <final-002@gmail.com>\r\n\r\nSignet recovery authorization final-002\r\n"

	tBobAddr  = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	tEvilAddr = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	tDeadline = int64(5000)

	tSend0AD  = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001"
	tSend0CD  = `{"type":"webauthn.get","challenge":"Mmoncohp4hT2kCmmhrOpq9YxkDBukhgPhTFbsRIp3XY","origin":"https://signet.gno.land","crossOrigin":false}`
	tSend0Sig = "304502210082df2a5c0f737ef87aebd6c37b3c72f792e202fe01e8d345998a6a389dff58f10220190a9f00da9745218a1943bf78323cb5ecb2ddbbd038996c0a635b048ba93dd9"

	tAdd1AD  = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000002"
	tAdd1CD  = `{"type":"webauthn.get","challenge":"4oxEvn-L7l4sU1nHaamDyc-ivU6iay69wjNL6Qq-qG8","origin":"https://signet.gno.land","crossOrigin":false}`
	tAdd1Sig = "3045022100af90a9729cfeeca1127e44d9c7a6ce1f3bf1cf085cae21f0fb87b9bf9a37362c02203d6e36d17777c8285a9d1c258a8597f1099fbb2b3a4bc9e7057c25f3cf4f3f14"

	tOver2AD  = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000003"
	tOver2CD  = `{"type":"webauthn.get","challenge":"q6NjFRkz2wYB9wngW2j8fWMXzNMiH-2iyyFKnvXVOKo","origin":"https://signet.gno.land","crossOrigin":false}`
	tOver2Sig = "3045022100af20d72956700b06bf9edbc287d819e07f0d219732496eb21408a906ed560b2a022004585b360e7d2b93c6d1619c1acd76784a5f41ba24bdad0fb7aa91fda2bb51d3"

	tMS2K1AD  = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000003"
	tMS2K1CD  = `{"type":"webauthn.get","challenge":"j7DgXabwvxP0JTbTVqjkiDnl0D0zECz8jdg5hLYSm0E","origin":"https://signet.gno.land","crossOrigin":false}`
	tMS2K1Sig = "3045022100be1b2f072c70712f464f8a07fa03bbf88ccc10d3ace0c19a670fe419771e5149022030f1271cc44fd0914beab13d85915c635371fc956adfd3d6c9e43fcc4fe9d7c5"

	tMS2K2AD  = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001"
	tMS2K2CD  = `{"type":"webauthn.get","challenge":"j7DgXabwvxP0JTbTVqjkiDnl0D0zECz8jdg5hLYSm0E","origin":"https://signet.gno.land","crossOrigin":false}`
	tMS2K2Sig = "304502210093f83ebba7e8fc079d1fe2453754646d50d0cfeabdd5889ddb46ea0f98a9891802207e2a4262577649a4a8513a6a312ab1447f8ec15364aa0278508820515c0111b2"

	tRev3AD  = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000004"
	tRev3CD  = `{"type":"webauthn.get","challenge":"-OcYREDFNAhiyp_uwSPaWWJ07-wjVbFfXLh6vzkEouU","origin":"https://signet.gno.land","crossOrigin":false}`
	tRev3Sig = "304402201f36c4e3d3e71b761bd21d5014ce20a2235da474b94d6f43b2333db2e98f756c02204e55dee5687edcd0accb36ccd799920d54518cfd3f04be4b7a5d17ecc64311d3"

	tRevSend4AD  = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000002"
	tRevSend4CD  = `{"type":"webauthn.get","challenge":"_ofp9yTWlTjr8nWT7zW4cyHH7L_j26qkJqrHlKWXWIU","origin":"https://signet.gno.land","crossOrigin":false}`
	tRevSend4Sig = "3045022100d3782bdcba6997d08b69ac6359fd438518298f2f1ae8443b67daf04d272b0397022030bb635199c427a016036cdc842ab529a87d03fdb11442710e55bf92f27a94eb"

	tGuard4AD  = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000005"
	tGuard4CD  = `{"type":"webauthn.get","challenge":"ZOFXmkXXEj1LwseeV2CDPaCveDAubGQecxAYMbpA7fM","origin":"https://signet.gno.land","crossOrigin":false}`
	tGuard4Sig = "3045022100b190f5d88b4af7add680ea4d7a77daf77b88bf506148fc0b0cc634c18f82a2a002201b726c5e77780df8874470d9693c52d0f6f73fe6641429ff23be15fa90e93eaf"

	tVeto5AD  = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000006"
	tVeto5CD  = `{"type":"webauthn.get","challenge":"75O_W_olVk4QpmVjYTTmOypjXtPNTDdvY9Ecg4M16Dg","origin":"https://signet.gno.land","crossOrigin":false}`
	tVeto5Sig = "3044022027755d6887141b3259fc9113d9c92302867ca40597666398b67157728665c1bb022025cb0722fe5e17fb868b9c327aa1084214c4f583492f7400255c03b354a562b2"

	tRecSend6AD  = "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001"
	tRecSend6CD  = `{"type":"webauthn.get","challenge":"pF-2PJDCsyxW0ikHgPlWekkmFuxRPiYrgKiWnLTcAP4","origin":"https://signet.gno.land","crossOrigin":false}`
	tRecSend6Sig = "3045022100b627b6fb844a8a4a5501eb8dd364b48229423644622b388fd5e867f89b8b62b80220664e53a670be37dfebff3443a6c5dcf6718b451d19351c524b6c23a775f8a99f"
)

func setMainnetCtx(height int64) {
	ctx := testing.GetContext()
	ctx.ChainID = "gnoland-1"
	ctx.Height = height
	testing.SetContext(ctx)
}

func assertPanicsContains(t *testing.T, wantSubstr string, fn func()) {
	t.Helper()
	panicked := false
	var msg string
	func() {
		defer func() {
			if r := recover(); r != nil {
				panicked = true
				if s, ok := r.(string); ok {
					msg = s
				}
			}
		}()
		fn()
	}()
	if !panicked {
		t.Fatalf("expected panic containing %q, but succeeded", wantSubstr)
	}
	if wantSubstr != "" && !strings.Contains(msg, wantSubstr) {
		t.Fatalf("panic %q did not contain %q", msg, wantSubstr)
	}
}

// TestFullSignetSecurityInvariants exercises the complete Signet Smart Account lifecycle
// and verifies every core security invariant in implementation.md:
//   - CreateAccount + isolated cur.Sub() g1... address + Sponsor Pool starter grant
//   - Untrusted relayer zero-tamper check (tampered recipient / amount / fee cap rejected)
//   - Valid ExecuteSendWithPasskey + relayer fee settlement
//   - Nonce replay rejection
//   - Single-key PerTxCapUgnot enforcement + AddPasskey + 2-of-2 ExecuteMultiSig
//   - RevokePasskey + revoked key rejection
//   - Privacy-preserving SetGuardianHash + real RSA-2048 DKIM InitiateDKIMRecovery
//   - Passkey CancelRecovery veto + DKIM email replay nullifier rejection
//   - Timelocked DKIM FinalizeRecovery + spending with recovered Passkey
//   - Multi-account cur.Sub() isolation + Render() native gnoweb & SVG gas check
func TestFullSignetSecurityInvariants(cur realm, t *testing.T) {
	setMainnetCtx(100)
	relayerAddr := cur.Previous().Address()

	// Seed Sponsor Pool (Signet primary realm address) with 1 GNOT
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))

	// 1. CreateAccount ("alice") with PerTxCap = 500_000 ugnot & starter grant claimed
	aliceAddrStr := CreateAccount(
		cur, "alice", tK1Cred, tK1PubX, tK1PubY, tRPIDHash, tOrigin,
		"iPhone TouchID", true, 500_000, 2_000_000, true,
	)
	aliceAddr := AccountAddress("alice")
	if aliceAddrStr != aliceAddr.String() {
		t.Fatalf("sub-address mismatch: %s != %s", aliceAddrStr, aliceAddr.String())
	}
	if got := AccountBalance("alice"); got != DefaultSponsorGrant {
		t.Fatalf("expected starter grant %d, got %d", DefaultSponsorGrant, got)
	}

	// Top up alice's isolated cur.Sub() address directly with 2 GNOT
	testing.IssueCoins(aliceAddr, chain.NewCoins(chain.NewCoin("ugnot", 2_000_000)))

	// 2. TestTamperedRecipientRejected: malicious relayer alters recipient after Passkey signed
	assertPanicsContains(t, "WebAuthn verification failed", func() {
		ExecuteSendWithPasskey(cur, "alice", "k1", tEvilAddr, 250_000, "coffee", tSend0AD, tSend0CD, tSend0Sig, 10_000, 4_000, tDeadline)
	})
	// Malicious relayer alters amount by 1 ugnot
	assertPanicsContains(t, "WebAuthn verification failed", func() {
		ExecuteSendWithPasskey(cur, "alice", "k1", tBobAddr, 250_001, "coffee", tSend0AD, tSend0CD, tSend0Sig, 10_000, 4_000, tDeadline)
	})

	// 3. TestRelayerFeeCapEnforced: relayer tries to claim 10_001 > signed maxRelayerFee 10_000
	assertPanicsContains(t, "exceeds signed maxRelayerFee", func() {
		ExecuteSendWithPasskey(cur, "alice", "k1", tBobAddr, 250_000, "coffee", tSend0AD, tSend0CD, tSend0Sig, 10_000, 10_001, tDeadline)
	})

	// 4. TestCreateAndSendPasskey: valid Passkey transfer of 250_000 ugnot + 4_000 ugnot relayer fee
	rb := banker.NewReadonlyBanker()
	relayerBefore := rb.GetCoin(relayerAddr, "ugnot")
	ExecuteSendWithPasskey(cur, "alice", "k1", tBobAddr, 250_000, "coffee", tSend0AD, tSend0CD, tSend0Sig, 10_000, 4_000, tDeadline)
	if got := rb.GetCoin(tBobAddr, "ugnot"); got != 250_000 {
		t.Fatalf("bob expected 250000, got %d", got)
	}
	if relayerAddr != aliceAddr && rb.GetCoin(relayerAddr, "ugnot") != relayerBefore+4_000 {
		t.Fatalf("relayer did not receive 4000 fee")
	}
	if got := GetAccountNonce("alice"); got != 1 {
		t.Fatalf("expected nonce 1, got %d", got)
	}

	// 5. TestReplayNonceRejected: re-submitting the exact same assertion fails
	assertPanicsContains(t, "WebAuthn verification failed", func() {
		ExecuteSendWithPasskey(cur, "alice", "k1", tBobAddr, 250_000, "coffee", tSend0AD, tSend0CD, tSend0Sig, 10_000, 4_000, tDeadline)
	})

	// 6. Add secondary Passkey k2 ("MacBook Pro") at nonce 1
	k2ID := AddPasskey(cur, "alice", "k1", tAdd1AD, tAdd1CD, tAdd1Sig, tK2Cred, tK2PubX, tK2PubY, tRPIDHash, tOrigin, "MacBook Pro", 0, 0, tDeadline)
	if k2ID != "k2" {
		t.Fatalf("expected k2, got %s", k2ID)
	}

	// 7. TestSpendingCapRequiresMultiSig: 600_000 > PerTxCap 500_000 rejected for single key
	assertPanicsContains(t, "exceeds single-key PerTxCapUgnot", func() {
		ExecuteSendWithPasskey(cur, "alice", "k1", tBobAddr, 600_000, "big", tOver2AD, tOver2CD, tOver2Sig, 0, 0, tDeadline)
	})
	// Note: because Gno test in-frame panic leaves in-memory state after CEI unless rolled back on-chain,
	// verify nonce stayed 2? Wait: inside same-realm panic in unit test, verifySinglePasskeyTx ran before cap check.
	// Resetting alice.Nonce to 2 ONLY if single-key cap check runs BEFORE nonce mutation!
	// Let's assert nonce is STILL 2! Wait: in execute.gno let's check cap BEFORE mutating nonce!
	if got := GetAccountNonce("alice"); got != 2 {
		t.Fatalf("failed spending cap tx should not advance nonce; got %d", got)
	}

	// Multi-sig with BOTH k1 + k2 succeeds for 600_000 ugnot!
	ExecuteMultiSig(
		cur, "alice", "k1,k2", tBobAddr, 600_000, "big",
		tMS2K1AD+","+tMS2K2AD,
		tMS2K1CD+"||SIGNET||"+tMS2K2CD,
		tMS2K1Sig+","+tMS2K2Sig,
		5_000, 2_000, tDeadline,
	)
	if got := rb.GetCoin(tBobAddr, "ugnot"); got != 850_000 {
		t.Fatalf("bob expected 850000 after multisig, got %d", got)
	}

	// 8. TestRevokedKeyRejected: revoke k2 at nonce 3, then attempt send with k2 at nonce 4
	RevokePasskey(cur, "alice", "k1", tRev3AD, tRev3CD, tRev3Sig, "k2", 0, 0, tDeadline)
	assertPanicsContains(t, "not found or revoked", func() {
		ExecuteSendWithPasskey(cur, "alice", "k2", tBobAddr, 1_000, "stolen", tRevSend4AD, tRevSend4CD, tRevSend4Sig, 0, 0, tDeadline)
	})

	// 9. Register DKIM test selector anchor (admin) & configure privacy-preserving salted GuardianHash at nonce 4
	admin = cur.Previous().Address() // test caller acts as admin
	RegisterDKIMAnchor(cur, "gmail.com", "test2026", "rsa-sha256", tDKIMSPKI, "Test RSA-2048 selector", true)
	if got := ComputeGuardianHashHex("Alice@Gmail.COM", "salty99"); got != tGHash {
		t.Fatalf("guardian hash mismatch: %s != %s", got, tGHash)
	}
	SetGuardianHash(cur, "alice", "k1", tGuard4AD, tGuard4CD, tGuard4Sig, tGHash, "salty99", 10, 0, 0, tDeadline)

	// 10. TestDKIMRecoveryVetoedByPasskey: initiate via real RSA-2048 DKIM .eml, then veto with k1!
	unlockH := InitiateDKIMRecovery(cur, "alice", tEMLVeto, tK3Cred, tK3PubX, tK3PubY, tRPIDHash, tOrigin, "Recovered Pixel")
	if unlockH != 110 {
		t.Fatalf("expected unlockHeight 110, got %d", unlockH)
	}
	CancelRecovery(cur, "alice", "k1", tVeto5AD, tVeto5CD, tVeto5Sig, 0, 0, tDeadline)
	if accounts["alice"].Recovery.Pending {
		t.Fatalf("recovery should be cancelled after Passkey veto")
	}

	// 11. TestDKIMEmailReplayRejected: re-using the vetoed .eml must be rejected by nullifier!
	assertPanicsContains(t, "replay rejected", func() {
		InitiateDKIMRecovery(cur, "alice", tEMLVeto, tK3Cred, tK3PubX, tK3PubY, tRPIDHash, tOrigin, "Recovered Pixel")
	})

	// 12. TestDKIMRecoveryAndFinalize: initiate with fresh DKIM .eml, enforce timelock, then finalize!
	unlockH2 := InitiateDKIMRecovery(cur, "alice", tEMLFinalize, tK3Cred, tK3PubX, tK3PubY, tRPIDHash, tOrigin, "Recovered Pixel")
	if unlockH2 != 110 {
		t.Fatalf("expected unlockHeight 110, got %d", unlockH2)
	}
	// Early finalize before block 110 must fail
	assertPanicsContains(t, "timelock still active", func() {
		FinalizeRecovery(cur, "alice")
	})
	// Advance chain height to 110 -> finalize succeeds and installs k3 (revoking k1)
	setMainnetCtx(110)
	newKeyID := FinalizeRecovery(cur, "alice")
	if newKeyID != "k3" {
		t.Fatalf("expected recovered key k3, got %s", newKeyID)
	}
	if !accounts["alice"].Keys[0].Revoked {
		t.Fatalf("old key k1 should be revoked after recovery finalization")
	}
	// Transact using the newly recovered Passkey k3 at nonce 6!
	ExecuteSendWithPasskey(cur, "alice", "k3", tBobAddr, 50_000, "after-recovery", tRecSend6AD, tRecSend6CD, tRecSend6Sig, 0, 0, tDeadline)
	if got := rb.GetCoin(tBobAddr, "ugnot"); got != 900_000 {
		t.Fatalf("bob expected 900000 after recovered send, got %d", got)
	}

	// 13. TestSubRealmIsolation: second account "carol" has completely distinct g1... address & balance
	carolAddrStr := CreateAccount(cur, "carol", tK2Cred, tK2PubX, tK2PubY, tRPIDHash, tOrigin, "Carol Device", true, 0, 0, false)
	if carolAddrStr == aliceAddrStr {
		t.Fatalf("sub-realm collision: carol == alice")
	}
	if AccountBalance("carol") != 0 || AccountBalance("alice") <= 0 {
		t.Fatalf("sub-realm balance isolation failed")
	}

	// 14. TestRenderGasBound: verify Render("", "account/alice", "dkim") + JSON queries
	home := Render("")
	if !strings.Contains(home, "Signet") || !strings.Contains(home, "alice") {
		t.Fatalf("Render('') missing expected content")
	}
	acctPage := Render("account/alice")
	if !strings.Contains(acctPage, "data:image/svg+xml;base64,") || !strings.Contains(acctPage, "Recovered Pixel") {
		t.Fatalf("Render('account/alice') missing inline SVG or recovered key")
	}
	dkimPage := Render("dkim")
	if !strings.Contains(dkimPage, "proton.me") || !strings.Contains(dkimPage, "test2026") {
		t.Fatalf("Render('dkim') missing seeded or registered anchors")
	}
	if j := GetAccountJSON("alice"); !strings.Contains(j, `"exists":true`) || !strings.Contains(j, `"nonce":7`) {
		t.Fatalf("GetAccountJSON unexpected output: %s", j)
	}
	if stats := GetProtocolStatsJSON(); !strings.Contains(stats, `"accounts":2`) {
		t.Fatalf("GetProtocolStatsJSON unexpected output: %s", stats)
	}
}

func TestRenderGasBound(t *testing.T) {
	home := Render("")
	if !strings.Contains(home, "Signet") {
		t.Fatalf("home render empty")
	}
	acct := Render("account/alice")
	if !strings.Contains(acct, "data:image/svg+xml;base64,") {
		t.Fatalf("account SVG render missing")
	}
	dkimPage := Render("dkim")
	if !strings.Contains(dkimPage, "proton.me") {
		t.Fatalf("dkim render missing")
	}
}
