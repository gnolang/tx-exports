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

	testECPub    = "0408afb1b68e42bf4e58c6c07168529370d186e8ca0a44417019f5e0b31a25124bd42814beafe684f62f0f6763768bf9ca83aee3c3372f69d266008e71fdda30ab"
	testEC2Pub65 = "04e7593cf7653f90f60aea82a0b49401d53a411667a804aafeef5cfc131ccd6528154ba873bdc8f31233e5a293674c03c63d85a3390334f707d49d4c601a975299"
	testEC2Pub64 = "e7593cf7653f90f60aea82a0b49401d53a411667a804aafeef5cfc131ccd6528154ba873bdc8f31233e5a293674c03c63d85a3390334f707d49d4c601a975299"
	testEdPub    = "fa8e9628699b16a00d1f7e7c7223628d8b3c7265bcd6287efbdb4d4c0cc6b5f9"
	testSessPub  = "19a24e787ff1c8d62d042a000fa84698bf6faa8176bcf52662c991bf5a88aa03"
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
		`{"type":"webauthn.get","challenge":"WglIFyZ0o8tg6yiIgtWrPS6GMR_ogEUnNlxW-_pnj-8","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304502200aed257e7a80aec66936cd85fa12bae519e32761a8628c1f5adb241218ca9e1b022100e839f3e79a5b7604982fedfb50e842af22fac1aa7973addcfaba646adda45eef",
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
		`{"type":"webauthn.get","challenge":"5zWlGpVfDiE6nlcz8ayAye3nB68IQkZUhtN68F2kcAA","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022058b95262dd323af400843316a2098b131e0918f48035739773bf129b9f7f43ec022100c51b527dc4a3933f5007143629f826075f29687dd6223c81750bb64bf9e240e8",
	)
	if b.GetCoin(bobAddr, DefaultDenom)-bobBefore != 1200000 || b.GetCoin(charlieAddr, DefaultDenom)-charlieBefore != 300000 {
		t.Fatalf("Batch transfer balances mismatch")
	}

	// Add Session Key + Execute Session Transfer + Revoke Session Key
	AddSessionKey(cross(cur), "alice", "agent1", testSessPub, 500000, 1000000, 999999,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000003",
		`{"type":"webauthn.get","challenge":"NxfJtqbt8L8Mq3Dgisnm3QYRqnnLHAQZUNK4t74lQ_8","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304502204f721a75b84f83782b0c809afdb4f6833918c3805cba0c4f0df2cc4a445a2f2d022100a7c791e97fd2092d98ce909e288179fe32a074f714cacf14e3642e3e548617b1",
	)
	ExecuteSessionTransfer(cross(cur), "alice", "agent1", bobAddr.String(), 250000, "api", "3bacaf1e7a74fec6c32d6c4698d58331a94ab6a0375430c82906b1fa94d35a9bb99bd8f522fbb34ef2f9228fd4966e276ef1859fc5afbe2ee88fbee46bc06600")
	RevokeSessionKey(cross(cur), "alice", "agent1",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000004",
		`{"type":"webauthn.get","challenge":"mWMtYJIym8eMXwtXOHs2kmurMVfRBpPdHNWnVU_eZPU","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022027d95c358fa4ad8973c8b4351e0dd667fdf188a16da5910bd2e4b0753eec29df022100f1bda60e38a626c670522f59b1681d7dc315d9300b3bc5577abcaab8a51a64e0",
	)

	// Configure Guardians -> 2-of-2 queues PendingRecovery -> premature ExecuteRecovery panics -> Owner CancelRecovery aborts!
	ConfigureGuardians(cross(cur), "alice", relayerAddr.String()+","+bobAddr.String(),
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000005",
		`{"type":"webauthn.get","challenge":"WwIstLIuLVbOjYkdnORpl4_mt_6wiJfUJsxs4e3vXVI","origin":"https://signet.gno.land","crossOrigin":false}`,
		"30450220672dba29460f4646d0f46a9a82724f0d96fc165099ca85dc740859ecf965898c022100b8e3346993fb422ece9bd0dd0984b89ad9464c1a8514b7da2e816c261c2ea625",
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
		`{"type":"webauthn.get","challenge":"8W5jz22CWAGfcEsafufhmUxxvN_07hAKLGoi_RAb65A","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022052b11ce555890496dede1d431df1e1d1bca46883dfc8bc56563797f8151b3cae022100dbeb8f622b3aea908080a7cc260d2d78f410238e029d6fb1c9d77c14b5062bec",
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
		`{"type":"webauthn.get","challenge":"wXIR3-SHIpTe32oHIMw178wrZPhQl3ca389_0-F4Yb4","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100b6ddf987fc06de328faa6ef07c9b2cb3a13dc846865d76c61735503867eaba71022013c5070e21e5b1068a1c74207fe27f972fbe2c10158b1e6cd6d55461f4c58bce",
	)

	if !strings.Contains(GetDomainPrefix(), "signet:v5:dev:") {
		t.Fatalf("unexpected domain prefix: %s", GetDomainPrefix())
	}
	if !strings.Contains(GetStatsJSON(), `"transactions":4`) {
		t.Fatalf("unexpected stats JSON: %s", GetStatsJSON())
	}
	if !strings.Contains(ListAccountsPaginatedJSON(0, 10), `"id":"alice"`) {
		t.Fatalf("paginated list missing alice")
	}
	if !strings.Contains(Render(""), "Signet v5:") || !strings.Contains(Render("alice"), "KeyRotated") {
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
		`{"type":"webauthn.get","challenge":"dMkH-Kr89d9oi4aTZAEwq_77LyQjsIbCqB4u79m__H4","origin":"https://signet.gno.land","crossOrigin":false}`,
		"06b3be95bc13e31846367dea37c302a1bcad0f1b3fb9fa932828f368d6436912b52ba415b28ad60b4e3e53bfc4148f0fd498918817909706aa8b1ec84ae5ec0d",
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
		`{"type":"webauthn.get","challenge":"WglIFyZ0o8tg6yiIgtWrPS6GMR_ogEUnNlxW-_pnj-8","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304502200aed257e7a80aec66936cd85fa12bae519e32761a8628c1f5adb241218ca9e1b022100e839f3e79a5b7604982fedfb50e842af22fac1aa7973addcfaba646adda45eef",
	)
	assertPanics(t, "passkey verification failed", func() {
		ExecuteTransfer(cross(cur), "alice", bobAddr.String(), 1000000, "coffee",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"WglIFyZ0o8tg6yiIgtWrPS6GMR_ogEUnNlxW-_pnj-8","origin":"https://signet.gno.land","crossOrigin":false}`,
			"304502200aed257e7a80aec66936cd85fa12bae519e32761a8628c1f5adb241218ca9e1b022100e839f3e79a5b7604982fedfb50e842af22fac1aa7973addcfaba646adda45eef",
		)
	})
}

func TestAdversarialSignCountRollbackRejected(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "scuser", -7, testECPub, 5000000)

	ExecuteTransfer(cross(cur), "scuser", bobAddr.String(), 100000, "init",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000005",
		`{"type":"webauthn.get","challenge":"G5ijdRcSkwLIAFg5_PjbJ3duY81SDpIgNZ7MNOP3zPU","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100850319bfa3e7fd50da4c020661f1c86e1a33441f075582be41226b64ab43a5390220796623b24462da4a9585a63e94562c3f7c7e2e0f956fd44865dba3a966bceea0",
	)
	assertPanics(t, "signCount rollback", func() {
		ExecuteTransfer(cross(cur), "scuser", bobAddr.String(), 100000, "zero",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000000",
			`{"type":"webauthn.get","challenge":"iPFCOkY5gPpDFw7AcoWNRtmG1aRxYSc6dgsro184hDQ","origin":"https://signet.gno.land","crossOrigin":false}`,
			"3044022012928a72d84de478c809fe281502ffdfad58debd26bbb6c970958e18f7249b7502205e0456776c1e7babe47ed023e942660214141af7c1bc87b214fc7528a17d76a9",
		)
	})
	assertPanics(t, "signCount rollback", func() {
		ExecuteTransfer(cross(cur), "scuser", bobAddr.String(), 100000, "eq",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000005",
			`{"type":"webauthn.get","challenge":"9hhgoIfZpvjKnj9CFwXhQJ7xWGN-dI963ttitc3xwT8","origin":"https://signet.gno.land","crossOrigin":false}`,
			"3045022100ef732462fe33ee364afd9c9d9a5b70942df6e5c06f59a5bf8ce093829195a6bd0220602c110b22218901cd8351f1ae47a176a617ebe9f6b2242c4bd9b8a6a8ff5fc4",
		)
	})
}

func TestAdversarialWebAuthnBindingsAndDomainSeparation(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "secuser", -7, testECPub, 5000000)

	assertPanics(t, "crossOrigin", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"3QiPweAtiRhkFaHx_on4nYov31vbqQJhD_vyMv9cfRI","origin":"https://signet.gno.land","crossOrigin":true}`,
			"30450220209489f53c83c24af1556051565e1a2bcd9fe6e605ef779cb6097d94e748b8fa02210088617aefdf1b92228cbb601c308822bbac39a0f592fb89ee46e95137afb3c214",
		)
	})
	assertPanics(t, "origin mismatch", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"3QiPweAtiRhkFaHx_on4nYov31vbqQJhD_vyMv9cfRI","origin":"https://evil.example","crossOrigin":false}`,
			"3044022003008bd00f22bb2d23d5bd0c69fb2e5039d31b1551818d1b045ec723c57f68b902207a5b235df6ba7ad0bdd19dfcdf477585d2088613e92f9632e1a368587ac8745d",
		)
	})
	assertPanics(t, "rpIdHash mismatch", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"9c180de0cd699ee78897c47cfdb3e7ee1d75906e31b7746a4747dea5369098370500000001",
			`{"type":"webauthn.get","challenge":"3QiPweAtiRhkFaHx_on4nYov31vbqQJhD_vyMv9cfRI","origin":"https://signet.gno.land","crossOrigin":false}`,
			"3045022100a77048b6926b4c7fc75f564834b3b333e68b49fc01ccd23d903ddefedfc525c902200a522a132a0f2ed2b3e8c9ac18d0ea64b109170a47127fc35345484269249b6e",
		)
	})
	assertPanics(t, "challenge mismatch", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"5v6G2aNTyYiatsP-qk6laVTJcglMsSmz8xj6Owc8Oyk","origin":"https://signet.gno.land","crossOrigin":false}`,
			"3046022100bf3a84e33f141397a8eccf84443fd63b84ac577d1c4622512e69688b8771bd8a02210099055a23d45c39f668d88a3ab46b1274e3ff01ea553e0bdcd779d38f1b8d8a80",
		)
	})
}

func TestAdversarialSessionCapsAllowanceAndAutoRevokeOnRecovery(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "suser", -7, testECPub, 5000000)
	AddSessionKey(cross(cur), "suser", "bot1", testSessPub, 300000, 500000, 999999,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"_sdP2l3T9zHvvuoE15lsAMDqMfl03ZSbVFPFpSCRUWc","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304402200aa804461efc57491ca85a28916f09c96003e55a8646d00c891372b007896f8f02200af8681137b654a136b8cf979f24373efc01ce98222223162818c4522e6de5f2",
	)

	assertPanics(t, "per-tx limit", func() {
		ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 400000, "over", "fac46900ced9b9b98d9a300692f910c18f5fda6c981335ce1be3b98c9f67a3e572d7928f35d8daf3a6c850e76dff7a83dc1f6df0ae748373d90d1aba7ef28404")
	})

	ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 300000, "ok1", "3beb9b08cdf0e1d50b2fb6f168b43e110dd4af52cbfa7a33481781443c0e693c7e392febc771d2e5c0ae600b70c23f939ab3e8711e447c5d111973cd8384fc0c")

	assertPanics(t, "remaining session allowance", func() {
		ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 250000, "overallow", "8d41644da9ee50e049d3ee3e52f3fed8781f75b1895e28792a9d7fc517e27c3802e8ce1d0215634055533a36e0cc7d012d1523a779d657ea1c19f12929ff8f0c")
	})

	ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+","+bobAddr.String(),
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000002",
		`{"type":"webauthn.get","challenge":"6sfRFmILCA37E-xNKfA4wLq5Sd1TH1BXBxfBmFTOvRM","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304402205a58b79012c8fbc2e8e2936e9e648698f05d4ce440f8ee839440c7ed167a1e3b02204fe083ff0ce1f07801ef9a29eed1156009bbb028e308c3353a4daa8140b5ee8f",
	)
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	ApproveRecovery(cross(cur), "suser", -8, testEdPub)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	if !ApproveRecovery(cross(cur), "suser", -8, testEdPub) {
		t.Fatalf("expected recovery queued")
	}
	testing.SkipHeights(RecoveryDelayBlocks)
	ExecuteRecovery(cross(cur), "suser")
	if len(accounts["suser"].SessionOrder) != 0 {
		t.Fatalf("expected revoked sessions to be pruned on ExecuteRecovery, got %d", len(accounts["suser"].SessionOrder))
	}

	assertPanics(t, "not found or revoked", func() {
		ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 100000, "ok2", "1900599e0f6616d9b6e66546b2721169ed5fd6bf42f38851b628871a35c29da76e8c9bd67b97344194f3c5ee6e0ae3ede40e2eae44a362a71225080219426203")
	})
}

func TestAdversarialSessionKeyExpiryEnforced(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "expuser", -7, testECPub, 5000000)
	AddSessionKey(cross(cur), "expuser", "shortbot", testSessPub, 100000, 500000, 500,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"BNzyCn8GlBREwPxjhZk_jwCcG7E49-queqCFgoCojs4","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3046022100faf017d497cbf6857a0a6bd0fd631c95f0618badb9842e65aeeda685e53aef560221008baddff946b82263db6050cfe5b75741b213fc94787b3aa86e92c28f6bf2b664",
	)
	// Advance block height strictly past ExpiryHeight (500)
	testing.SkipHeights(600)
	assertPanics(t, "session key expired", func() {
		ExecuteSessionTransfer(cross(cur), "expuser", "shortbot", bobAddr.String(), 50000, "late", "e87bf559089049772924ad122815eaa1f14a3e7c8ef89407a5d70422b0e5cb02899fa6d0c4af05192291cd767e86f3d5cafe512e9ded057e5a178af5b236c90b")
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
		`{"type":"webauthn.get","challenge":"_sdP2l3T9zHvvuoE15lsAMDqMfl03ZSbVFPFpSCRUWc","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304402200aa804461efc57491ca85a28916f09c96003e55a8646d00c891372b007896f8f02200af8681137b654a136b8cf979f24373efc01ce98222223162818c4522e6de5f2",
	)
	ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+","+bobAddr.String(),
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000002",
		`{"type":"webauthn.get","challenge":"6sfRFmILCA37E-xNKfA4wLq5Sd1TH1BXBxfBmFTOvRM","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304402205a58b79012c8fbc2e8e2936e9e648698f05d4ce440f8ee839440c7ed167a1e3b02204fe083ff0ce1f07801ef9a29eed1156009bbb028e308c3353a4daa8140b5ee8f",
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

	// Guardian 2 joins -> queues PendingRecovery -> Guardian 1 retracts vote -> PendingRecovery MUST be invalidated!
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	if !ApproveRecovery(cross(cur), "suser", -7, testEC2Pub65) {
		t.Fatalf("expected PendingRecovery to be queued")
	}
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	if ApproveRecovery(cross(cur), "suser", -8, testEdPub) {
		t.Fatalf("switching vote to another proposal must not queue")
	}
	if accounts["suser"].PendingRecovery != nil {
		t.Fatalf("vote retraction failed to invalidate PendingRecovery")
	}
	testing.SkipHeights(RecoveryDelayBlocks)
	assertPanics(t, "no pending recovery queued", func() {
		ExecuteRecovery(cross(cur), "suser")
	})
}
