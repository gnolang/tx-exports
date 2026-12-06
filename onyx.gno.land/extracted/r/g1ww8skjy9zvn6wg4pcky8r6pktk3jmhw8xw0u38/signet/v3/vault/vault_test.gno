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

	testECPub    = "04a4eabc5cac1f1414095b887383ac55985bc89aede3a8e75636b8eeece313876964011f81a7804a36d375dc9ea39737e3e2b934293a0e2f153a90992e917e143a"
	testEC2Pub65 = "048407a64d6118ac8c990e50512eed6f5f935ba933379de05a19e2a90ba7f494245f22c0c40e7852c36662c3c4f52215d0ac2f48d897b8022edbdf8ecb450f30cb"
	testEC2Pub64 = "8407a64d6118ac8c990e50512eed6f5f935ba933379de05a19e2a90ba7f494245f22c0c40e7852c36662c3c4f52215d0ac2f48d897b8022edbdf8ecb450f30cb"
	testEdPub    = "b8d866aa87952237445e19f41c2f06c26e6a5ad96129dc7f3ae8edc0e5c7da85"
	testSessPub  = "0b3bc696cc124afb7e34a354d235101ab9839a64a3d92caf9c6655ea2f84d60d"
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
		`{"type":"webauthn.get","challenge":"ii1XZLztaB_PFxqv2oDbqfd7hQTsUpngxMmE0TCTp0U","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3046022100a363ee6275fd4480d089c2a6da50aa2d3c3255ab848f7036a8d6de7266192e97022100897c1eed386f5fec89f2a17cbef9f53a88cd5365d17685e687402941105d0bdc",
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
		`{"type":"webauthn.get","challenge":"DvdCh5jFR_7_4Wnv_6biIL0GtzAkckI2A0us-ppNCyw","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100927e1c3659109190320b7d3a897bed735cd99ed75bc683f7c72883e3f6409eba022053cc52335ee938f9608e0fe08a360a69dad79af390407634016d5cbfc2a260bd",
	)
	if b.GetCoin(bobAddr, DefaultDenom)-bobBefore != 1200000 || b.GetCoin(charlieAddr, DefaultDenom)-charlieBefore != 300000 {
		t.Fatalf("Batch transfer balances mismatch")
	}

	// Add Session Key + Execute Session Transfer + Revoke Session Key
	AddSessionKey(cross(cur), "alice", "agent1", testSessPub, 500000, 1000000, 999999,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000003",
		`{"type":"webauthn.get","challenge":"sypzOZvYexuAxRgKi54qoqOZFZiFMnsvx38u-yfzpIk","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304602210085ce098d295d16759ab9fef9dcc5f995109b767deb6b5654ac97ca206e434a67022100fac13461161d5fd47aa260b6f5e20899cb35bf1d2086acd613b1eb63b983861e",
	)
	ExecuteSessionTransfer(cross(cur), "alice", "agent1", bobAddr.String(), 250000, "api", "a99169c08069d7f366ceeeaf739d443752bc83cde7a547c1b939310e273d3c3aa806b00a45084e10a3f41f84290e30df60bf80fe4ea844cd3c98e4ab67aa3001")
	RevokeSessionKey(cross(cur), "alice", "agent1",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000004",
		`{"type":"webauthn.get","challenge":"9cErcyekjnYn8QCb1u3MAsbvmRelOZ19Is50slsOYAw","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100937080ce64befe593a662182d71e25c35f1a3c9d3e114a93853fadf72a3dca3c0220360272b9ff7787d8a3697bec73ac028bc373fd79745c1557514c0aeb0f82c508",
	)

	// Configure Guardians -> 2-of-2 queues PendingRecovery -> premature ExecuteRecovery panics -> Owner CancelRecovery aborts!
	ConfigureGuardians(cross(cur), "alice", relayerAddr.String()+","+bobAddr.String(),
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000005",
		`{"type":"webauthn.get","challenge":"oLJ6WidHchuxiBQLW56F1gTdjtMATM9jOPhg_gY9VjQ","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304502203e2b109dc6909e3a1d8b1c43bf6ac2e10920bfcb632bc4a8938c87fd42d9c343022100fffcb063cecd1cbda7a7a6499ff9fe527fa95a939834f34e0176378b999ebfbd",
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
		`{"type":"webauthn.get","challenge":"ldYMLNXubmrCr3BMyzvRINtbOxG4pvpNm3MeWGmxF20","origin":"https://signet.gno.land","crossOrigin":false}`,
		"30440220010a9f258ade9ddc0f27f98bc35b6db7be8e47f10fa32fb00a38628410da8bd902207b4ada80f9ede3e9c9afcb68562ded1af036a5a8a2a1824bc7c3b0e2b7b3619c",
	)
	if accounts["alice"].PendingRecovery != nil {
		t.Fatalf("CancelRecovery did not clear PendingRecovery")
	}

	// Re-queue 2-of-2 ES256 rotation, advance chain height by RecoveryDelayBlocks, and finalize!
	testing.SetRealm(testing.NewUserRealm(relayerAddr))
	ApproveRecovery(cross(cur), "alice", -7, testEC2Pub65)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	if !ApproveRecovery(cross(cur), "alice", -7, testEC2Pub64) {
		t.Fatalf("expected recovery to queue")
	}
	testing.SkipHeights(RecoveryDelayBlocks)
	ExecuteRecovery(cross(cur), "alice")
	if accounts["alice"].Alg != -7 || accounts["alice"].PubKeyHex != testEC2Pub65 {
		t.Fatalf("ES256 key rotation did not update account cleanly")
	}

	// Prove newly rotated ES256 key signs and executes a transfer!
	ExecuteTransfer(cross(cur), "alice", bobAddr.String(), 100000, "post-rot",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"x0kbuynW6-jJ-WigwNXCL3ucU-PJdMoxnoFGUNDAoH8","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3046022100a3144666544a63b6de3847a065b030e0cfa78d9b0d24c970b5d82277246006dc022100bad39e346729354f6d156d5bd44ada55c6f3e68cd66942b1ccc780e07244a038",
	)

	if !strings.Contains(GetDomainPrefix(), "signet:v3:dev:") {
		t.Fatalf("unexpected domain prefix: %s", GetDomainPrefix())
	}
	if !strings.Contains(GetStatsJSON(), `"transactions":4`) {
		t.Fatalf("unexpected stats JSON: %s", GetStatsJSON())
	}
	if !strings.Contains(ListAccountsPaginatedJSON(0, 10), `"id":"alice"`) {
		t.Fatalf("paginated list missing alice")
	}
	if !strings.Contains(Render(""), "Signet v3:") || !strings.Contains(Render("alice"), "KeyRotated") {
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
		`{"type":"webauthn.get","challenge":"jEU7skbv9opjyEcGXuh9pnbPbscDX_ZncVYwtFYltYU","origin":"https://signet.gno.land","crossOrigin":false}`,
		"8f7f2161aa5c31af9012c1dd2a8a57d60a3e108880486a95f71ce4aacb763e0d2de42b13307dd85c547d00301b714f2a2785aedeb4147bb367000861edc0a70a",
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
		`{"type":"webauthn.get","challenge":"ii1XZLztaB_PFxqv2oDbqfd7hQTsUpngxMmE0TCTp0U","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3046022100a363ee6275fd4480d089c2a6da50aa2d3c3255ab848f7036a8d6de7266192e97022100897c1eed386f5fec89f2a17cbef9f53a88cd5365d17685e687402941105d0bdc",
	)
	assertPanics(t, "passkey verification failed", func() {
		ExecuteTransfer(cross(cur), "alice", bobAddr.String(), 1000000, "coffee",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"ii1XZLztaB_PFxqv2oDbqfd7hQTsUpngxMmE0TCTp0U","origin":"https://signet.gno.land","crossOrigin":false}`,
			"3046022100a363ee6275fd4480d089c2a6da50aa2d3c3255ab848f7036a8d6de7266192e97022100897c1eed386f5fec89f2a17cbef9f53a88cd5365d17685e687402941105d0bdc",
		)
	})
}

func TestAdversarialSignCountRollbackRejected(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "scuser", -7, testECPub, 5000000)

	ExecuteTransfer(cross(cur), "scuser", bobAddr.String(), 100000, "init",
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000005",
		`{"type":"webauthn.get","challenge":"8W71YkZ27POyHRX0vYqRYlYw9ZckOYXZgXj3MySJ9MM","origin":"https://signet.gno.land","crossOrigin":false}`,
		"30440220197c8ba4721658e04c437df0ed8eebe0535d8bb9aa5a8e4eb3f7e3bc4c7f1123022000cbf36b2bedd865a5fbfef9d57d395c616265256da1d54df695779c2dcb7b13",
	)
	assertPanics(t, "signCount rollback", func() {
		ExecuteTransfer(cross(cur), "scuser", bobAddr.String(), 100000, "zero",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000000",
			`{"type":"webauthn.get","challenge":"8qqZgp2BxBWYbrXcWFMNlzfZ3HZn8I_LETaG3JidyjU","origin":"https://signet.gno.land","crossOrigin":false}`,
			"3045022100cc978953eb57ea366ae4749f2f3fba2bd53d1f060c7529b512f5993a8d3014d602201680a09af81fa3938381cbace0c93e6016a6d438b29e9029bf9d7450720a0e28",
		)
	})
	assertPanics(t, "signCount rollback", func() {
		ExecuteTransfer(cross(cur), "scuser", bobAddr.String(), 100000, "eq",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000005",
			`{"type":"webauthn.get","challenge":"zCIp5F_1xQmMc1IclZL46UeMCJ7gKBU4vPrIEx6fpUw","origin":"https://signet.gno.land","crossOrigin":false}`,
			"3044022022a5bc0b34cff2e748426c54adefc99faa57b6158effaf91ea0ac4d98527d16902203a3856c19f8004415009bda796848b60af36e75fc953958e9e925a027af41914",
		)
	})
}

func TestAdversarialWebAuthnBindingsAndDomainSeparation(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "secuser", -7, testECPub, 5000000)

	assertPanics(t, "crossOrigin", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"P8wiFpeCC4J3iPcnkC7F88SkXGZQasRYc-Jlonq9SBs","origin":"https://signet.gno.land","crossOrigin":true}`,
			"3045022000b8c2ece16e3f7ae63d0f4959e68afc377fa8e8c8b208e01bc41bf574678da70221009c3b3395b1eab21b10a24e4c632c5ebc7ad569536b6c3a79a1faa6af9a025354",
		)
	})
	assertPanics(t, "origin mismatch", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"P8wiFpeCC4J3iPcnkC7F88SkXGZQasRYc-Jlonq9SBs","origin":"https://evil.example","crossOrigin":false}`,
			"3045022100fd636fb30682deb59c79dba41adf8ff287ab66281b86184461106e8246d9ed2c022032de1bc0f018f410830054649edceb9b01d10fab9dfed264f7c7f53bd210760d",
		)
	})
	assertPanics(t, "rpIdHash mismatch", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"9c180de0cd699ee78897c47cfdb3e7ee1d75906e31b7746a4747dea5369098370500000001",
			`{"type":"webauthn.get","challenge":"P8wiFpeCC4J3iPcnkC7F88SkXGZQasRYc-Jlonq9SBs","origin":"https://signet.gno.land","crossOrigin":false}`,
			"30450220231485af4dc74d10af9f818c95b28b3c2acd39f73f0ed963ac7ca06a89e07a2002210089044303e323e7644b0ddf94bb60b113f9757be13fe4677da14fd660b9262d68",
		)
	})
	assertPanics(t, "challenge mismatch", func() {
		ExecuteTransfer(cross(cur), "secuser", bobAddr.String(), 100000, "x",
			"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
			`{"type":"webauthn.get","challenge":"5v6G2aNTyYiatsP-qk6laVTJcglMsSmz8xj6Owc8Oyk","origin":"https://signet.gno.land","crossOrigin":false}`,
			"304502200f1bfc1cdd386a082aff0a6ffe4a784648ad2e4ea2a04cf7fa378db0246a3c85022100aa4800c957d3931bb6cce206f9cffaf43b914a593442671fb2bc3b39b83cf0cb",
		)
	})
}

func TestAdversarialSessionCapsAllowanceAndAutoRevokeOnRecovery(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "suser", -7, testECPub, 5000000)
	AddSessionKey(cross(cur), "suser", "bot1", testSessPub, 300000, 500000, 999999,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"eAExWrNTtsYwRB8e21pDL2liv4gJyQofHfBMKhEnmbY","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100998e6bb80b7766b3db513be2bcd2dfdde867f31a3545062ea60b0b4b2718dca602205bff00cb78e22b01c666347ddea5910559005001ce6f46f6d0e8240264094bc8",
	)

	assertPanics(t, "per-tx limit", func() {
		ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 400000, "over", "8046eb665eab0e2611918eea3261249dd6b6334a411f0513309486d7b60b996706959815edc632c8873605342d983446b6ca080eddace10b9ac5d2fee2ef2407")
	})

	ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 300000, "ok1", "9f88163caf57967c06cb23e5f7ae25e108a3a9cbd571f31b0f106e37b522ca0510f34e9a55116278239cd105334ecbb1bcb0b34ce264fb1e74f549c29730350c")

	assertPanics(t, "remaining session allowance", func() {
		ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 250000, "overallow", "1ef8a5a490b83330062150b5b28001fcea961cb3bc55868105e3847f81addd4599a7475cd852432e91cd63021eadad42349368ca520ad7b42f5bac6f5638920c")
	})

	ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+","+bobAddr.String(),
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000002",
		`{"type":"webauthn.get","challenge":"HrWdVFKIZswPjmhrYp82I0amkWR2Jg4lHQYr2yzv4Fw","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3044022020f66dcf6e770c42a60c08364f847f4caac0e19861bee1c4b806939f099e0d2a02206a6cf60d3bf9b29ef3313c828b975fc734190abdff0424053b19777fae4a13fb",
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
		ExecuteSessionTransfer(cross(cur), "suser", "bot1", bobAddr.String(), 100000, "ok2", "72d77b0ae894ad4721ed8718a4965589cd83189425f80ab84bd391e44bc8111d05b631dad91919c0c81426d5a9fb276e824b136948bf5c84106c7fe474834604")
	})
}

func TestAdversarialSessionKeyExpiryEnforced(cur realm, t *testing.T) {
	resetVault()
	fundAndCreateAccount(cur, "expuser", -7, testECPub, 5000000)
	AddSessionKey(cross(cur), "expuser", "shortbot", testSessPub, 100000, 500000, 500,
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000001",
		`{"type":"webauthn.get","challenge":"3585ftpuSAQ0tCdAQKkmtswCY2YniUtcvaRkWsieevY","origin":"https://signet.gno.land","crossOrigin":false}`,
		"304402201a942b6c36ed3966bdcb59a2445d8bd1335b47273c4e7ce762261ce490bc122302204e6d66cb5f1249036555fe27a5bf9d337bcc7ccde9580eb4b06c6791e0c674c1",
	)
	// Advance block height strictly past ExpiryHeight (500)
	testing.SkipHeights(600)
	assertPanics(t, "session key expired", func() {
		ExecuteSessionTransfer(cross(cur), "expuser", "shortbot", bobAddr.String(), 50000, "late", "71a5fd4e0235b575816bd79b2bc025b7c988484985a5ea9e7272a28a7034b0544526c54b5e8a07b0ef20b85e09a182df5637429c2f180265588423f814c1980d")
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
		`{"type":"webauthn.get","challenge":"eAExWrNTtsYwRB8e21pDL2liv4gJyQofHfBMKhEnmbY","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3045022100998e6bb80b7766b3db513be2bcd2dfdde867f31a3545062ea60b0b4b2718dca602205bff00cb78e22b01c666347ddea5910559005001ce6f46f6d0e8240264094bc8",
	)
	ConfigureGuardians(cross(cur), "suser", relayerAddr.String()+","+bobAddr.String(),
		"a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000002",
		`{"type":"webauthn.get","challenge":"HrWdVFKIZswPjmhrYp82I0amkWR2Jg4lHQYr2yzv4Fw","origin":"https://signet.gno.land","crossOrigin":false}`,
		"3044022020f66dcf6e770c42a60c08364f847f4caac0e19861bee1c4b806939f099e0d2a02206a6cf60d3bf9b29ef3313c828b975fc734190abdff0424053b19777fae4a13fb",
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
