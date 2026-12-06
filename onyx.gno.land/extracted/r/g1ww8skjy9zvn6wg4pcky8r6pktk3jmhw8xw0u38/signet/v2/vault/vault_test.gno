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

	testECPub   = "04c664790f62d5f8e675f6bc89ec9249e540857737082ac939114a852e498d8748bf104fe13d045bbbb2091fd403981bc6588d941d790342684d9009fa2ad46866"
	testEdPub   = "c5c9bd746b901bfa9cdc0fa48ef4be01514ff030eb0eb95ec9ddf6129478189d"
	testSessPub = "23a94920191f901f6c4553d574950678e1687b33dfebfd940eb27b40f0994d59"
)

func vaultAddr() address {
	return chain.PackageAddress(VaultPkgPath)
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

func TestEndToEndES256Lifecycle(cur realm, t *testing.T) {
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
		`{"type":"webauthn.get","challenge":"8zIu-3nN6553l91NcLbrXojBAKXJrO1TLGxzVtu-D1c","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100e0be4036461e2ffe5789bf38eaee499f9b7c6143008c213bdce494adaea6abbd022042292ae15b1433f65e516567bad875034d833db97995c44c6207ee5ab6e90056",
	)
	if b.GetCoin(bobAddr, DefaultDenom)-bobBefore != 1000000 {
		t.Fatalf("Passkey transfer did not arrive")
	}

	// Atomic Batch Passkey Transfer (0.2 GNOT -> Bob, 0.3 GNOT -> Charlie in 1 signature)
	ExecuteBatchTransfer(cross(cur), "alice", bobAddr.String()+","+charlieAddr.String(), "200000,300000", "split",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000002",
		`{"type":"webauthn.get","challenge":"cFXge5I8l0vD0zAyNMUyVSdPZQ9ZsKhA041cKpZCHC0","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100d55bda3f5aeef2b47312ff21c71d72d5dc29909d791bb92c4d5f06ae1814cf0302206df02f61c4b71762ffb63eba5bf57eed543d8eed02cfbe54f2b9c7a68e23a347",
	)
	if b.GetCoin(bobAddr, DefaultDenom)-bobBefore != 1200000 || b.GetCoin(charlieAddr, DefaultDenom)-charlieBefore != 300000 {
		t.Fatalf("Batch transfer balances mismatch")
	}

	// Add Session Key + Execute Session Transfer + Revoke Session Key
	AddSessionKey(cross(cur), "alice", "agent1", testSessPub, 500000, 1000000, 999999,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000003",
		`{"type":"webauthn.get","challenge":"XpoOzSelcXKcOxWGSH5J4DlwOWxm1w4t4esoTsSq5gA","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3044022004351eae9531d3ddb9d230a77733165f995be2fd124cef3d2b46ff5b8c14b0e50220104eed10ca126c1051277456d3534c73075837de344d046a2321b73af8919acd",
	)
	ExecuteSessionTransfer(cross(cur), "alice", "agent1", bobAddr.String(), 250000, "api", "1ca32bb6d0d32820730e9d0e2f23154acb5ec6990d3ecfa95194433d4d7772bbb312659160f9ed482273fe5cb0e365b7550f61c3e63bd76f0bc2adc89bad1f02")
	if accounts["alice"].BalanceUgnot != 4250000 {
		t.Fatalf("unexpected balance after session tx: %d", accounts["alice"].BalanceUgnot)
	}
	RevokeSessionKey(cross(cur), "alice", "agent1",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000004",
		`{"type":"webauthn.get","challenge":"n13JUHNTbe7o3d2OnSQuldGd6hNJtlBSlpjq6Mmbk5A","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304602210082f41c49f9bb5315d12191a94629bee37163ab58bb48b91de9f5bf65ad0f7884022100cb7ba4cf4361572bccf3d4caad6b2988cb984feac20cba48290b9d3f0a690e7e",
	)
	if !accounts["alice"].Sessions["agent1"].Revoked {
		t.Fatalf("session key was not revoked")
	}

	// Configure Guardians -> 1/2 vote -> Owner CancelRecovery -> 2/2 Recovery
	ConfigureGuardians(cross(cur), "alice", relayerAddr.String()+","+bobAddr.String(),
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000005",
		`{"type":"webauthn.get","challenge":"MAqu4Z8-6jI_TZZBv8mMLo-rFGSBYVANDATJKlclLsA","origin":"https://signet.gno.land","crossOrigin":false}`,
		"30450221009216f15aac5e785ba74ab7c5cdfef2932dc8102bab74a3a8825c305b8412126e02204c4ace4b5c0666b291b667c9bd5301be039a5345444b010659b6d2c17679bf98",
	)
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	if ApproveRecovery(cross(cur), "alice", -8, testEdPub) {
		t.Fatalf("1/2 vote should not rotate")
	}
	CancelRecovery(cross(cur), "alice",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000006",
		`{"type":"webauthn.get","challenge":"y0S8oDrWkbLzYm-8RItn2fY5uGYuuOcPdYy8syndwn0","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100ba8ffe30442c9685ad809a6e8baa6ccbdd7a4b23f2862675086bd05823afde8f0220439ae128af29c20d9f7b9bd800b74f118eb461fc35a823b87dabda163ee1077a",
	)
	if len(accounts["alice"].GuardianVotes) != 0 {
		t.Fatalf("CancelRecovery did not clear votes")
	}

	// Full 2-of-2 recovery
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	if ApproveRecovery(cross(cur), "alice", -8, testEdPub) {
		t.Fatalf("1/2 vote after cancel should not rotate")
	}
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	if !ApproveRecovery(cross(cur), "alice", -8, testEdPub) {
		t.Fatalf("2/2 vote should rotate key")
	}
	if accounts["alice"].Alg != -8 || accounts["alice"].PubKeyHex != testEdPub {
		t.Fatalf("key rotation failed")
	}

	// Verify JSON, Challenge helpers, & Render
	if !strings.Contains(GetDomainPrefix(), "signet:v2:dev:") {
		t.Fatalf("unexpected domain prefix: %s", GetDomainPrefix())
	}
	if !strings.Contains(GetStatsJSON(), `"transactions":3`) {
		t.Fatalf("unexpected stats JSON: %s", GetStatsJSON())
	}
	if !strings.Contains(GetAccountJSON("alice"), `"guardianCount":2`) {
		t.Fatalf("unexpected account JSON: %s", GetAccountJSON("alice"))
	}
	if !strings.Contains(Render(""), "Signet: Native Passkey Smart Accounts") || !strings.Contains(Render("alice"), "KeyRotated") {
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
		`{"type":"webauthn.get","challenge":"7h_WE4cMrw4aSOFWOS6c-MY09orLyndx5kCxTaQb3g0","origin":"https://signet.gno.land","crossOrigin":false}`,
		"1755f5181e4af1f985db16f0a17def023a60da96150abdecc142661aead783962850438cc7fafb19339fed0c3cb59186bf11bfb1d439fe0adceeedaad73d7f04",
	)
	if b.GetCoin(bobAddr, DefaultDenom)-bobBefore != 500000 {
		t.Fatalf("Ed25519 Passkey transfer failed")
	}
}

func TestAdversarialCrossRealmCreateAccountAndDepositBlocked(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "alice", -7, testECPub, 4000000)

	// Simulate malicious intermediary realm calling CreateAccount with OriginSend spoofed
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
		`{"type":"webauthn.get","challenge":"8zIu-3nN6553l91NcLbrXojBAKXJrO1TLGxzVtu-D1c","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100e0be4036461e2ffe5789bf38eaee499f9b7c6143008c213bdce494adaea6abbd022042292ae15b1433f65e516567bad875034d833db97995c44c6207ee5ab6e90056",
	)
	// Exact replay must fail (nonce incremented from 0 -> 1)
	assertPanics(t, "passkey verification failed", func() {
		ExecuteTransfer(cross(cur), "alice", bobAddr.String(), 1000000, "coffee",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"8zIu-3nN6553l91NcLbrXojBAKXJrO1TLGxzVtu-D1c","origin":"https://signet.gno.land","crossOrigin":false}`,
			"3045022100e0be4036461e2ffe5789bf38eaee499f9b7c6143008c213bdce494adaea6abbd022042292ae15b1433f65e516567bad875034d833db97995c44c6207ee5ab6e90056",
		)
	})
}

func TestAdversarialSignCountRollbackRejected(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "scuser", -7, testECPub, 5000000)

	// First tx sets LastSignCount = 5
	ExecuteTransfer(cross(cur), "scuser", bobAddr.String(), 100000, "init",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000005",
		`{"type":"webauthn.get","challenge":"SKNXU4zYJD4S3jwascVE9K2EFgyzn9dpqAPt-4ZO1-4","origin":"https://signet.gno.land","crossOrigin":false}`,
		"30450220252108ef63e8a817d84945230b754f8fe84ac8792ddd9c6771defd79d014dc00022100e6d14e46fa97f16ad23615307142b500aee1d38a98f283dcd7c0b0281747dcf4",
	)
	// Rollback to 0 must panic!
	assertPanics(t, "signCount rollback", func() {
		ExecuteTransfer(cross(cur), "scuser", bobAddr.String(), 100000, "zero",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000000",
			`{"type":"webauthn.get","challenge":"dtTV0TLZ9_KD2Z2iZgSPij0zdh5JvBhrxUmtBRH84kM","origin":"https://signet.gno.land","crossOrigin":false}`,
			"3046022100d8313d946aaaeff6f9ee0d808735ef3cac5da7c27ea53b42c10683f81e56c5e3022100b780ac31b2ca5057d6e44d977784567c2071ab9ce7752e7e0d124513422e61da",
		)
	})
	// Equal signCount (5 <= 5) must panic!
	assertPanics(t, "signCount rollback", func() {
		ExecuteTransfer(cross(cur), "scuser", bobAddr.String(), 100000, "eq",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000005",
			`{"type":"webauthn.get","challenge":"UJeEBzeTzqDdfdkNJkxHOktZbgdA1kWKlpp9socUTL8","origin":"https://signet.gno.land","crossOrigin":false}`,
			"304502200c03c2d9c002a4c3a229e3cafddbc259dfd776d6e99095b0b8acd2bba537d5e9022100cf44d32b0dcf0d22d5f7595e049b90246f295efce2fc32784bba349a72e68679",
		)
	})
}

func TestAdversarialWebAuthnBindingsAndDomainSeparation(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "secuser", -7, testECPub, 5000000)

	assertPanics(t, "crossOrigin", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"jg0IcOyiBM4aO9f5TJh5qbhfE__otQxioNbrhgwBxNo","origin":"https://signet.gno.land","crossOrigin":true}`,
			"304502206c71886214ec636267ecbc686b3e48c919ad11989370b1afccd9c06045a99ab00221008e0bf5f1846cbc82fc57196ec2a556ae9a69bad939a6f036444802102785abba",
		)
	})
	assertPanics(t, "origin mismatch", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"jg0IcOyiBM4aO9f5TJh5qbhfE__otQxioNbrhgwBxNo","origin":"https://evil.example","crossOrigin":false}`,
			"304402206f2ff47af0f688675310be45e6659192383f8fd7d0092fdc163f0362985ffe2d02204ce00298e1d25abbe63ed655a3c3525dc9f776554c2d7fd334696bb9086e30f9",
		)
	})
	assertPanics(t, "rpIdHash mismatch", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"9c180de0cd699ee78897c47cfdb3e7ee1d75906e31b7746a4747dea5369098370500000001",
			`{"type":"webauthn.get","challenge":"jg0IcOyiBM4aO9f5TJh5qbhfE__otQxioNbrhgwBxNo","origin":"https://signet.gno.land","crossOrigin":false}`,
			"3044022009412eb217709a8cacb0ac42d07b226da6a521734f9bb9b8983c2eb0e9bd51ad02205810fd4b98cad92a0a532f68adc83450e31bf17e9af7a49178b33f5c27ffa43f",
		)
	})
	assertPanics(t, "challenge mismatch", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"5v6G2aNTyYiatsP-qk6laVTJcglMsSmz8xj6Owc8Oyk","origin":"https://signet.gno.land","crossOrigin":false}`,
			"304502203a72aba55227221f62e122fcae8bb8a6e60614f2b2df4b5549779a2fa9d1fd79022100fb5fef9c6161c852396a325d457f42d5c1e30185154ca6ecfd74cf8ef7a231fb",
		)
	})
}

func TestAdversarialSessionCapsExpiryAndAutoRevokeOnRecovery(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "suser", -7, testECPub, 5000000)
	AddSessionKey(cross(cur), "suser", "bot1", testSessPub, 300000, 500000, 200,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"gFdVmTs3hp30MRXkJkuIonqR6iQKPNl2AxfPBgR0lo4","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100f8a9e0108569d9e9e85773f44ca27518c68feb27ad7f12cae4e7c8e15f8abcc20220554f99a47252818ee2301b0aefd62973a5e4aa2993f1411bfaf83b47af191ef8",
	)

	// Exceed MaxPerTx (400k > 300k)
	assertPanics(t, "per-tx limit", func() {
		ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 400000, "over", "1c5c0ae16fa04f4ae60e7de38ed57cfbb39d27f5d6b03ec1071622bfcbd603a54cb6265634f0a33809981ec5d6544003fabad2f942dfc14f2fd1e4374a55e608")
	})

	// Valid 300k transfer (remaining allowance = 200k)
	ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 300000, "ok1", "86880cf2db9d6e6b38c450642f6ecd3d71f058075efeea84f51f045e374349a95348490ddf64f0295b3dd5208c6f0251cf82ff5b2da266451f903820989d4308")

	// Exceed remaining allowance (250k > 200k)
	assertPanics(t, "remaining session allowance", func() {
		ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 250000, "overallow", "55f1ad8ba0027689bfce7de328b15e1f844eae0d7c8a9455854c4b0eaadccb827aeea102493c0644205d572c12348919a216cba2815ae68326026e02ec0f080b")
	})

	// Configure guardians & rotate key -> MUST auto-revoke bot1!
	ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+","+bobAddr.String(),
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000002",
		`{"type":"webauthn.get","challenge":"zhYqiu75xK5E5YrIIcSuj96KKHw4I7Ns2VHjIjKFrv8","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3046022100d5fa8f7ec9bf1772156ac9b2c2e2c57b81fb1366978c171a0231d2d5256a419d02210094cb8490613033b763423f92245c769e4d8d5f77383519d59918b55f66747ac0",
	)
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	ApproveRecovery(cross(cur), "suser", -8, testEdPub)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	if !ApproveRecovery(cross(cur), "suser", -8, testEdPub) {
		t.Fatalf("expected recovery rotation")
	}

	// Now valid session sig must be rejected because recovery auto-revoked all sessions
	assertPanics(t, "revoked", func() {
		ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 100000, "ok2", "74666de70ce9f6a7dfe8fa4c6d4e8445f34dfd50a3398c305f4ae9e9834eb156f170301eadd8d727a431d2022dbb83c3a5da1b1d81503b96c9c4883303c66502")
	})
}

func TestAdversarialGuardianSecurityAndStrictValidation(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "suser", -7, testECPub, 5000000)

	// Duplicate guardian rejected (no silent drop)
	assertPanics(t, "duplicate guardian", func() {
		ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+","+relayerAddr.String(), "00", "{}", "00")
	})
	// Invalid guardian rejected
	assertPanics(t, "invalid guardian", func() {
		ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+",not-an-addr", "00", "{}", "00")
	})
	// >5 guardians rejected (no silent truncation)
	assertPanics(t, "between 2 and 5", func() {
		ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+","+bobAddr.String()+","+charlieAddr.String()+","+relayerAddr.String()+","+bobAddr.String()+","+charlieAddr.String(), "00", "{}", "00")
	})

	// Valid guardian setup (nonce 0 -> need nonce 1 match? Actually suser has nonce 0, use AddSessionKey first or test guardian voting directly)
	AddSessionKey(cross(cur), "suser", "bot1", testSessPub, 300000, 500000, 200,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"gFdVmTs3hp30MRXkJkuIonqR6iQKPNl2AxfPBgR0lo4","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100f8a9e0108569d9e9e85773f44ca27518c68feb27ad7f12cae4e7c8e15f8abcc20220554f99a47252818ee2301b0aefd62973a5e4aa2993f1411bfaf83b47af191ef8",
	)
	ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+","+bobAddr.String(),
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000002",
		`{"type":"webauthn.get","challenge":"zhYqiu75xK5E5YrIIcSuj96KKHw4I7Ns2VHjIjKFrv8","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3046022100d5fa8f7ec9bf1772156ac9b2c2e2c57b81fb1366978c171a0231d2d5256a419d02210094cb8490613033b763423f92245c769e4d8d5f77383519d59918b55f66747ac0",
	)

	// Non-guardian rejected
	testing.SetRealm(testing.NewUserRealm(charlieAddr))
	assertPanics(t, "not a guardian", func() {
		ApproveRecovery(cross(cur), "suser", -8, testEdPub)
	})

	// Same guardian voting twice does NOT reach quorum
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	if ApproveRecovery(cross(cur), "suser", -8, testEdPub) {
		t.Fatalf("first vote should not rotate")
	}
	if ApproveRecovery(cross(cur), "suser", -8, testEdPub) {
		t.Fatalf("duplicate vote from same guardian must not reach 2/2 quorum")
	}

	// Duplicate account ID rejected
	assertPanics(t, "already registered", func() {
		fundAndCreateAccount(cur, "suser", -7, testECPub, 0)
	})
}
