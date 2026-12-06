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
	charlieAddr = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")

	testECPub    = "0433df20bdab937843432cc401ceaa2f53b4aadbc8a45570d07f226d72224150bfe4ae8e8436c1cc6a74824064ebce6e441026876c21997e904c1e356647d4ac82"
	testEC2Pub65 = "049c1c9e4bc3d40f2755905115f9aa0142b33373ae5f9c63d9b280cc710e4fb60e49f424ccdbb93fa2b83439f5a457d616680e3c231daa746e971e9b9f774578d0"
	testEC2Pub64 = "9c1c9e4bc3d40f2755905115f9aa0142b33373ae5f9c63d9b280cc710e4fb60e49f424ccdbb93fa2b83439f5a457d616680e3c231daa746e971e9b9f774578d0"
	testEdPub    = "a04625dd4d1f3e2521c7aebbb3787e0c962b0c55a1e7b9931fff7ce81435427c"
	testSessPub  = "f5d5aaa5b19f28e4cd144ddc48e6a64178b6773a3d214f54c0f6831badf83a31"
)

func vaultAddr() address {
	return chain.PackageAddress(realmPkgPath)
}

func fundAndCreateAccount(cur realm, id string, alg int, pubHex string, deposit int64) {
	vAddr := vaultAddr()
	if deposit > 0 {
		testing.IssueCoins(relayerAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, deposit)))
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, deposit)))
		testing.SetRealm(testing.NewUserRealm(relayerAddr))
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(relayerAddr, vAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, deposit)))
	} else {
		testing.SetOriginSend(chain.Coins{})
		testing.SetRealm(testing.NewUserRealm(relayerAddr))
	}
	CreateAccount(cross(cur), id, "signet.gno.land", "https://signet.gno.land", alg, pubHex, true)
}

func assertPanics(t *testing.T, substr string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected panic containing %q, but did not panic", substr)
	}
	if substr != "" {
		msg, ok := r.(string)
		if !ok || !strings.Contains(msg, substr) {
			t.Fatalf("expected panic containing %q, got %v", substr, r)
		}
	}
}

func TestEndToEndES256LifecycleAndTimelockedRotation(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "alice", -7, testECPub, 5000000)

	// Deposit additional 1 GNOT
	testing.IssueCoins(relayerAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 1000000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 1000000)))
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(relayerAddr, vaultAddr(), chain.NewCoins(chain.NewCoin(DefaultDenom, 1000000)))
	Deposit(cross(cur), "alice")
	if accounts["alice"].BalanceUgnot != 6000000 {
		t.Fatalf("expected 6000000 balance after deposit, got %d", accounts["alice"].BalanceUgnot)
	}

	// Single Passkey Transfer (1 GNOT -> Bob)
	bobBefore := b.GetCoin(bobAddr, DefaultDenom)
	charlieBefore := b.GetCoin(charlieAddr, DefaultDenom)
	ExecuteTransfer(cross(cur), "alice", bobAddr.String(), 1000000, "coffee",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"KdbsFBP6JihfcLJDO8h3S3jc9e-YXZ_eytkp2ewI7Ss","origin":"https://signet.gno.land","crossOrigin":false}`,
		"30450221009c0d869c08ed028b87746b489abde08e84125279557b3b2dae4681ec0c664e5b022058d37aaa17ab2a591fa34d01987b317e343c56acf96f99dedfaa8592f89061a1",
	)
	if b.GetCoin(bobAddr, DefaultDenom)-bobBefore != 1000000 {
		t.Fatalf("Passkey transfer did not arrive")
	}

	// Verify ComputeBatchTransferChallengeHex canonicalizes whitespace identically to ExecuteBatchTransfer
	chWithSpaces := ComputeBatchTransferChallengeHex("alice", " "+bobAddr.String()+" , "+charlieAddr.String()+" ", " 200000 , 300000 ", "split")
	chCompact := ComputeBatchTransferChallengeHex("alice", bobAddr.String()+","+charlieAddr.String(), "200000,300000", "split")
	if chWithSpaces != chCompact {
		t.Fatalf("batch challenge canonicalization mismatch: %s vs %s", chWithSpaces, chCompact)
	}

	// Atomic Batch Passkey Transfer with whitespace in CSV
	ExecuteBatchTransfer(cross(cur), "alice", " "+bobAddr.String()+" , "+charlieAddr.String()+" ", " 200000 , 300000 ", "split",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000002",
		`{"type":"webauthn.get","challenge":"qz3tgR8t2AXqNScYV0rSiaSnKtIJ_AqoXy4QjjSF_hY","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100bb49e3ea2b08720bd198fab820f90dd2127452f33d71b27adf0d1227ceb3ae870220497a87c4d05a9d9aec57d96c1d1a6b913b135fabfc54eefab6958152b68aaada",
	)
	if b.GetCoin(bobAddr, DefaultDenom)-bobBefore != 1200000 || b.GetCoin(charlieAddr, DefaultDenom)-charlieBefore != 300000 {
		t.Fatalf("Batch transfer balances mismatch")
	}

	// Add Session Key + Execute Session Transfer + Revoke Session Key
	AddSessionKey(cross(cur), "alice", "agent1", testSessPub, 500000, 1000000, 999999,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000003",
		`{"type":"webauthn.get","challenge":"YkOCHWsfhsT5L8ERW5gCbtl6pTqqN6tXKV9LoViHyFY","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100ff319801bb474c6cc06bfa29faa59c8767789450ad68b61181a3c482c328cb6b02204ddbf515a11fc1e6589994c97593db847cd6faae1f83773c400c7c5d0f9c96e5",
	)
	ExecuteSessionTransfer(cross(cur), "alice", "agent1", bobAddr.String(), 250000, "api", "f88f8c8bbebf7b95f9ff71185f3ecd81c9fe8741b4b60581c3f0fe255bce901e90acb71365ebc85ea2b9b943beb68d66728ff4399167580fbc1e6e115b860f0f")
	RevokeSessionKey(cross(cur), "alice", "agent1",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000004",
		`{"type":"webauthn.get","challenge":"2O6fPaillEQKoA0zQZRPZalblAv-fFiNiayEQOP6TkM","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3044022066e1a399246f935780a1c3be7b95e4be7e59d82ec379b3fb555d49530547a05e02207913b145b4fef19132986641f044acf4720947338c3cf6bd74be2a73bc4bb28f",
	)

	// Configure Guardians -> 2-of-2 queues PendingRecovery -> premature ExecuteRecovery panics -> Owner CancelRecovery aborts!
	ConfigureGuardians(cross(cur), "alice", relayerAddr.String()+","+bobAddr.String(),
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000005",
		`{"type":"webauthn.get","challenge":"kSKGQN3JJXNX73gNeEq2CbzBei-l4LiuC3oV6JY43zc","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3046022100cd41a41722d6c890fcfe36dd499679e4caff0e356f7fca2b7037cd042a825458022100e9ecdfdcec59973d8be69b225d2154a753663fdaa5661c86ef4da884889e70ec",
	)
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	if ApproveRecovery(cross(cur), "alice", -7, testEC2Pub65) {
		t.Fatalf("1/2 vote should not queue recovery")
	}
	// Guardian 2 votes using 64-byte raw P-256 key -> MUST canonicalize and merge with Guardian 1's 65-byte vote!
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	if !ApproveRecovery(cross(cur), "alice", -7, testEC2Pub64) {
		t.Fatalf("64-byte and 65-byte P-256 votes failed to canonicalize into 2/2 quorum")
	}
	// Premature execution before RecoveryDelayBlocks must panic!
	assertPanics(t, "timelock has not elapsed", func() {
		ExecuteRecovery(cross(cur), "alice")
	})
	// Owner cancels queued recovery during timelock window!
	CancelRecovery(cross(cur), "alice",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000006",
		`{"type":"webauthn.get","challenge":"GFyiGQ4FhVHRYeAWYGKslfFUE0ucuTHudVaWsJOfYRs","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3046022100ae818e137609e22bcb9e3441711d9549ff9f3aea29b15eb42b638ee8baddeb2002210091d8ec2b06c99445b9d900d42d195ada85e4c9450cf9457c81cb16a63fffa074",
	)
	if accounts["alice"].PendingRecovery != nil {
		t.Fatalf("CancelRecovery did not clear PendingRecovery")
	}

	// Re-queue 2-of-2 ES256 rotation, test timelock-reset griefing immunity, advance height, and finalize!
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	ApproveRecovery(cross(cur), "alice", -7, testEC2Pub65)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	if !ApproveRecovery(cross(cur), "alice", -7, testEC2Pub64) {
		t.Fatalf("expected recovery to queue")
	}
	origExecHeight := accounts["alice"].PendingRecovery.ExecutableHeight
	testing.SkipHeights(10)
	// Re-calling ApproveRecovery for the same queued proposal MUST NOT reset ExecutableHeight!
	ApproveRecovery(cross(cur), "alice", -7, testEC2Pub65)
	if accounts["alice"].PendingRecovery.ExecutableHeight != origExecHeight {
		t.Fatalf("timelock-reset griefing detected: %d != %d", accounts["alice"].PendingRecovery.ExecutableHeight, origExecHeight)
	}
	testing.SkipHeights(RecoveryDelayBlocks - 10)
	ExecuteRecovery(cross(cur), "alice")
	if accounts["alice"].Alg != -7 || accounts["alice"].PubKeyHex != testEC2Pub65 {
		t.Fatalf("ES256 key rotation did not update account cleanly")
	}

	// Prove newly rotated ES256 key signs and executes a transfer!
	ExecuteTransfer(cross(cur), "alice", bobAddr.String(), 100000, "post-rot",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"FOA4rd9pOeLJbhON6NH5f81G5UE0Glbi-Ymbi3FwXE8","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304402203cab77f8aec4fd5b58855d30b0f195c1a468600d190c10048631df42fac7ff620220514995352e7a0cca5f29f9c42aa829f2a96008ea1d5f71d3bbc55fd034e961e3",
	)

	if !strings.Contains(GetDomainPrefix(), "signet:v4:dev:") {
		t.Fatalf("unexpected domain prefix: %s", GetDomainPrefix())
	}
	if !strings.Contains(GetStatsJSON(), `"transactions":4`) {
		t.Fatalf("unexpected stats JSON: %s", GetStatsJSON())
	}
	if !strings.Contains(ListAccountsPaginatedJSON(0, 10), `"id":"alice"`) {
		t.Fatalf("paginated list missing alice")
	}
	if !strings.Contains(Render(""), "Signet v4:") || !strings.Contains(Render("alice"), "KeyRotated") {
		t.Fatalf("Render output missing expected data")
	}
}

func TestEndToEndEd25519PasskeyAccount(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "eduser", -8, testEdPub, 2000000)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bobBefore := b.GetCoin(bobAddr, DefaultDenom)

	ExecuteTransfer(cross(cur), "eduser", bobAddr.String(), 500000, "ed-tx",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"TwS9NUpkX3A5GsvueK3UyvEb3bGeI7isUt3JgH5MkD4","origin":"https://signet.gno.land","crossOrigin":false}`,
		"4ae117b5882c30452696db56e1b75e31a2c97c8bb52f7ebe3646571ee9574f9738b33d4f743668ea5bd00058af3a1bf5266633de2fe1a6ff02cafd2b97121702",
	)
	if b.GetCoin(bobAddr, DefaultDenom)-bobBefore != 500000 {
		t.Fatalf("Ed25519 Passkey transfer failed")
	}
}

func TestAdversarialCrossRealmCreateAccountAndDepositBlocked(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "alice", -7, testECPub, 4000000)

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/evil"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 4000000)))
	assertPanics(t, "direct user call required", func() {
		CreateAccount(cross(cur), "attacker", "signet.gno.land", "https://signet.gno.land", -7, testECPub, true)
	})
	assertPanics(t, "direct user call required", func() {
		Deposit(cross(cur), "alice")
	})
}

func TestAdversarialNonceReplayRejected(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "alice", -7, testECPub, 5000000)
	ExecuteTransfer(cross(cur), "alice", bobAddr.String(), 1000000, "coffee",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"KdbsFBP6JihfcLJDO8h3S3jc9e-YXZ_eytkp2ewI7Ss","origin":"https://signet.gno.land","crossOrigin":false}`,
		"30450221009c0d869c08ed028b87746b489abde08e84125279557b3b2dae4681ec0c664e5b022058d37aaa17ab2a591fa34d01987b317e343c56acf96f99dedfaa8592f89061a1",
	)
	assertPanics(t, "passkey verification failed", func() {
		ExecuteTransfer(cross(cur), "alice", bobAddr.String(), 1000000, "coffee",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"KdbsFBP6JihfcLJDO8h3S3jc9e-YXZ_eytkp2ewI7Ss","origin":"https://signet.gno.land","crossOrigin":false}`,
			"30450221009c0d869c08ed028b87746b489abde08e84125279557b3b2dae4681ec0c664e5b022058d37aaa17ab2a591fa34d01987b317e343c56acf96f99dedfaa8592f89061a1",
		)
	})
}

func TestAdversarialSignCountRollbackRejected(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "scuser", -7, testECPub, 5000000)

	ExecuteTransfer(cross(cur), "scuser", bobAddr.String(), 100000, "init",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000005",
		`{"type":"webauthn.get","challenge":"RDIIoeWVO9g6f7q9ofPBfLjClhYw2rHv8JhSFDrH8VE","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100908d277bfe8857b81179bfc9fcf5519971b5ec86f8ff6b0b33af4d6f27965698022041f8162951e41450e657f829342ad765d2fadbd99fe283aa1eeb1de19194e851",
	)
	assertPanics(t, "signCount rollback", func() {
		ExecuteTransfer(cross(cur), "scuser", bobAddr.String(), 100000, "zero",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000000",
			`{"type":"webauthn.get","challenge":"L3ntTFJ5lhojARcvES0MhbHs0WTJflqiz5W1gxs6g4I","origin":"https://signet.gno.land","crossOrigin":false}`,
			"3044022072cc6b5afa705a0c7451005c38d375f34590094d3e2ead74768f9e9806001ad602202ebd2a982de222d54ac5738aa3a5019a5358e64cea108b50862ceafd93f04992",
		)
	})
	assertPanics(t, "signCount rollback", func() {
		ExecuteTransfer(cross(cur), "scuser", bobAddr.String(), 100000, "eq",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000005",
			`{"type":"webauthn.get","challenge":"ry8KYY6u0mTSgYASnm8EmkK8kzcLnSN3kmNuyvzZ7xI","origin":"https://signet.gno.land","crossOrigin":false}`,
			"30460221008de58ede151ad7820b6bc9ed5d1b2828a234f6354926fa38a56e6da51bff1c490221009458e344143c075c17bdae49a3e852e4e6d8e28411f84a950b6e28c2c3134272",
		)
	})
}

func TestAdversarialWebAuthnBindingsAndDomainSeparation(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "secuser", -7, testECPub, 5000000)

	assertPanics(t, "crossOrigin", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"yuNdmegbW5U77f3vAJM-Q-nOOA0xDvXMDvesKIbQjqc","origin":"https://signet.gno.land","crossOrigin":true}`,
			"3046022100ac603fb021fe2b809d6a05c4a0223b738c5467ea09619905535b9bbdb9ef6f15022100f9528cdea491c2055f752431468625b2ae959878ee30f6fb8a069cbd7da70970",
		)
	})
	assertPanics(t, "origin mismatch", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"yuNdmegbW5U77f3vAJM-Q-nOOA0xDvXMDvesKIbQjqc","origin":"https://evil.example","crossOrigin":false}`,
			"30460221008b8bb905b10bcb8f7435e5c34bb8b358f35c46f80f1b4865d6c3bc5251ca009102210085bb1ce532e4937a06a219508d822bad8a0e45a3e9031b1543d61d433641d1ec",
		)
	})
	assertPanics(t, "rpIdHash mismatch", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"9c180de0cd699ee78897c47cfdb3e7ee1d75906e31b7746a4747dea5369098370500000001",
			`{"type":"webauthn.get","challenge":"yuNdmegbW5U77f3vAJM-Q-nOOA0xDvXMDvesKIbQjqc","origin":"https://signet.gno.land","crossOrigin":false}`,
			"3046022100b9031a8ed73c0020686db680c080db222a7ce8fcc454718c8775d3848c215687022100bc05642f1b3b3811b1e72a91c7a271a1f1285c21cb867338a9c32d04b9ed1276",
		)
	})
	assertPanics(t, "challenge mismatch", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"5v6G2aNTyYiatsP-qk6laVTJcglMsSmz8xj6Owc8Oyk","origin":"https://signet.gno.land","crossOrigin":false}`,
			"3045022100b4f355430df728b27bfd8110e7ba7d7899ccb1af5c67480004e7f10f6d2cadf8022077aff61a371c0ed8f8f3f6981a52a6093ad3179d7587390e9a9ac42d1696228e",
		)
	})
}

func TestAdversarialSessionCapsAllowanceAndAutoRevokeOnRecovery(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "suser", -7, testECPub, 5000000)
	AddSessionKey(cross(cur), "suser", "bot1", testSessPub, 300000, 500000, 999999,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"cd0ItvYe9GWP9awpxsZm_n3RoiAOmflooIh8gftxxTc","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100d6daa32de679c7b9aedd16f95af2eeb0a203f9813e77dc5316d3561bf82a8600022003ea147aedc1cf38c47f6a2ae4b60f248b526fea215a8b432eed629d3c2a8137",
	)

	assertPanics(t, "per-tx limit", func() {
		ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 400000, "over", "8e62e043a7e72389f433167bf89410ae050126002c6273bcce91873a1acc50a5fa505d43754799ea2790ee6a08f9dec2ea84e14a74a8e834dad2728a3bf90300")
	})

	ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 300000, "ok1", "f38ad9df87daf3dfd38f4d896e43e627e231b40a277031b29ca51097e14fd1a202515f91e5b496a63262d5e45acc32168f6b1f03c0dd691a6e38ebe346bdc704")

	assertPanics(t, "remaining session allowance", func() {
		ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 250000, "overallow", "bae3019d06e28c9df30c6ed40dfde85fcebbf55687793c6d059429312c43cf2c131043d4ced719b47c076b9aa863164e6283fcba592c4e8e9e1cce87ae18250e")
	})

	ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+","+bobAddr.String(),
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000002",
		`{"type":"webauthn.get","challenge":"Ze6uOTQQx3uCzS1XMyRnn7NEFj1qcx_LUKrEFf6EO5U","origin":"https://signet.gno.land","crossOrigin":false}`,
		"30450221009cebb487c3fc8f67f042b1611a92dd38dc7d6e70d66afe98b4c093a08d7bfbcd0220357a5faa782ff95c08511752db1019b11d01d313d2cf34eb647302aaea058056",
	)
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	ApproveRecovery(cross(cur), "suser", -8, testEdPub)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	if !ApproveRecovery(cross(cur), "suser", -8, testEdPub) {
		t.Fatalf("expected recovery queued")
	}
	testing.SkipHeights(RecoveryDelayBlocks)
	ExecuteRecovery(cross(cur), "suser")

	assertPanics(t, "revoked", func() {
		ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 100000, "ok2", "dd48841d8cf8e40abaaf42211893c8365ffe32d016ef447837f354af60a620e7f7f1175361e047259c2f3c793f2372c68ff66c70eafaa49e21ff4c15953b7e02")
	})
}

func TestAdversarialSessionKeyExpiryEnforced(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "expuser", -7, testECPub, 5000000)
	AddSessionKey(cross(cur), "expuser", "shortbot", testSessPub, 100000, 500000, 500,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"SFIlwd1b5wROoxcIjLvo_el_YH-KZAU0vjYKLAfBWPI","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3046022100d60de1ac5056f839cbcf7c99b1c5ce051d78117acf0c291e72f09aa2d24c18290221009edc7da40edcdea72afbbc50b55da5cec6948933e475cc1e7f6ebbb5cf4778e0",
	)
	// Advance block height strictly past ExpiryHeight (500)
	testing.SkipHeights(600)
	assertPanics(t, "session key expired", func() {
		ExecuteSessionTransfer(cross(cur), "expuser", "shortbot", bobAddr.String(), 50000, "late", "742dbd27525c5f78053df5c885d9d5d03c6d4d4f6d70b7ffa1befbabd7500209a8132c791a52debd64c19adb66b52bd373f2f63c7aa869b57a2a438bff33f401")
	})
}

func TestAdversarialGuardianSecurityAndMarkdownSanitization(cur realm, t *testing.T) {
	resetVault()
	// Markdown injection in rpID / origin must be rejected on CreateAccount
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	assertPanics(t, "forbidden characters", func() {
		CreateAccount(cross(cur), "badmd", "evil.com`[phish](http://x)", "https://signet.gno.land", -7, testECPub, true)
	})

	fundAndCreateAccount(cur, "suser", -7, testECPub, 5000000)

	assertPanics(t, "duplicate guardian", func() {
		ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+","+relayerAddr.String(), "00", "{}", "00")
	})
	assertPanics(t, "invalid guardian", func() {
		ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+",not-an-addr", "00", "{}", "00")
	})
	assertPanics(t, "between 2 and 5", func() {
		ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+","+bobAddr.String()+","+charlieAddr.String()+","+relayerAddr.String()+","+bobAddr.String()+","+charlieAddr.String(), "00", "{}", "00")
	})

	AddSessionKey(cross(cur), "suser", "bot1", testSessPub, 300000, 500000, 999999,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"cd0ItvYe9GWP9awpxsZm_n3RoiAOmflooIh8gftxxTc","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100d6daa32de679c7b9aedd16f95af2eeb0a203f9813e77dc5316d3561bf82a8600022003ea147aedc1cf38c47f6a2ae4b60f248b526fea215a8b432eed629d3c2a8137",
	)
	ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+","+bobAddr.String(),
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000002",
		`{"type":"webauthn.get","challenge":"Ze6uOTQQx3uCzS1XMyRnn7NEFj1qcx_LUKrEFf6EO5U","origin":"https://signet.gno.land","crossOrigin":false}`,
		"30450221009cebb487c3fc8f67f042b1611a92dd38dc7d6e70d66afe98b4c093a08d7bfbcd0220357a5faa782ff95c08511752db1019b11d01d313d2cf34eb647302aaea058056",
	)

	// Non-guardian rejected
	testing.SetRealm(testing.NewUserRealm(charlieAddr))
	assertPanics(t, "not a guardian", func() {
		ApproveRecovery(cross(cur), "suser", -8, testEdPub)
	})

	// Same guardian voting twice does NOT reach quorum, and switching votes replaces prior vote (no map bloat)
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	if ApproveRecovery(cross(cur), "suser", -8, testEdPub) {
		t.Fatalf("first vote should not queue")
	}
	if ApproveRecovery(cross(cur), "suser", -8, testEdPub) {
		t.Fatalf("duplicate vote from same guardian must not reach 2/2 quorum")
	}
	ApproveRecovery(cross(cur), "suser", -7, testEC2Pub65)
	if len(accounts["suser"].GuardianChoice) != 1 {
		t.Fatalf("guardian choice map bloated: %d", len(accounts["suser"].GuardianChoice))
	}
}
