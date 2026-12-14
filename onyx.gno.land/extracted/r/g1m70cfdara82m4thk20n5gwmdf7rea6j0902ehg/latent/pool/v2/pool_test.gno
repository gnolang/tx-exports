package pool

import (
	"chain"
	"chain/banker"
	"encoding/hex"
	"strings"
	"testing"

	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/imt"
	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/wots"
)

func assertAborts(t *testing.T, name string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("%s: expected cross-realm abort, but succeeded", name)
	}
}

func TestV2Groth16ShieldedWithdraw(cur realm, t *testing.T) {
	depositor := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	recipient := address(testPoolRecipientAddr)
	relayer := address(testPoolRelayerAddr)
	realmAddr := chain.PackageAddress("gno.land/r/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/pool/v2")

	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(NativeDenom, DefaultDenomination)))
	testing.SetRealm(testing.NewUserRealm(depositor))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(NativeDenom, DefaultDenomination)))

	idx := Deposit(cross(cur), 1, testPoolCommitmentHex)
	if idx != 0 {
		t.Fatalf("expected leaf index 0, got %d", idx)
	}

	testing.SetRealm(testing.NewUserRealm(relayer))
	testing.SetOriginSend(nil)
	Withdraw(cross(cur), 1, testPoolRootHex, testPoolNullifierHex, recipient, relayer, testPoolRelayerFee, testPoolProofHex)

	if !IsNullifierSpent(1, testPoolNullifierHex) {
		t.Fatal("nullifier must be spent after Groth16 Withdraw")
	}
}

func TestQuantumSunsetTurnstileAndWOTSExit(cur realm, t *testing.T) {
	guardian := DefaultGuardian
	depositor := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	pqRecipient := address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	relayer := address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	attacker := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	realmAddr := chain.PackageAddress("gno.land/r/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/pool/v2")

	// Create Pool #2 specifically for Quantum Sunset lifecycle testing.
	testing.SetRealm(testing.NewUserRealm(guardian))
	pid := CreateDefaultPool(cross(cur), "1 GNOT PQ Turnstile Pool", DefaultDenomination, guardian)

	// Prepare a PQ-ready note:
	//   secret = SHA256_253(noteEntropy, pqPKHash)
	//   commitment = SHA256_253(nullifier, secret)
	var nullifier, noteEntropy, skSeed, pubSeed [32]byte
	nullifier[31] = 0x55
	noteEntropy[31] = 0x77
	skSeed[31] = 0xaa
	pubSeed[31] = 0xbb

	pqPKHash := wots.DerivePublicKeyHash(skSeed, pubSeed)
	_, commitment, nullifierHash := DerivePQNoteCommitment(nullifier, noteEntropy, pqPKHash)

	commitHex := hex.EncodeToString(commitment[:])
	nullifierHex := hex.EncodeToString(nullifier[:])
	entropyHex := hex.EncodeToString(noteEntropy[:])
	pubSeedHex := hex.EncodeToString(pubSeed[:])
	pkHashHex := hex.EncodeToString(pqPKHash[:])
	nulHashHex := hex.EncodeToString(nullifierHash[:])

	// 1. Deposit 1 GNOT into Pool #2 before Quantum Sunset.
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(NativeDenom, DefaultDenomination)))
	testing.SetRealm(testing.NewUserRealm(depositor))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(NativeDenom, DefaultDenomination)))
	leafIdx := Deposit(cross(cur), pid, commitHex)
	if leafIdx != 0 {
		t.Fatalf("expected leaf index 0, got %d", leafIdx)
	}

	// Build depth-8 single-leaf SHA-256 Merkle sibling path (zeros[0..7]).
	refTree := imt.NewSHA256(DefaultTreeDepth, 1)
	var pathBytes []byte
	for level := 0; level < DefaultTreeDepth; level++ {
		z := refTree.ZeroHash(level)
		pathBytes = append(pathBytes, z[:]...)
	}
	merklePathHex := hex.EncodeToString(pathBytes)

	const fee int64 = 10_000
	exitMsg := ExitMessagePQ(pid, nulHashHex, pqRecipient, relayer, fee)
	wotsSigHex := hex.EncodeToString(wots.Sign(skSeed, pubSeed, exitMsg))

	// 2. EmergencyExitPQ MUST fail before Quantum Sunset is activated.
	testing.SetRealm(testing.NewUserRealm(relayer))
	testing.SetOriginSend(nil)
	assertAborts(t, "EmergencyExitPQ before Quantum Sunset blocked", func() {
		EmergencyExitPQ(cross(cur), pid, nullifierHex, entropyHex, pubSeedHex, pkHashHex, merklePathHex, leafIdx, pqRecipient, relayer, fee, wotsSigHex)
	})

	// 3. Unauthorized address CANNOT activate Quantum Sunset.
	testing.SetRealm(testing.NewUserRealm(attacker))
	assertAborts(t, "unauthorized Quantum Sunset blocked", func() {
		ActivateQuantumSunset(cross(cur), pid, "fake alarm")
	})

	// 4. Guardian activates Quantum Sunset (one-way LAWS circuit breaker).
	testing.SetRealm(testing.NewUserRealm(guardian))
	ActivateQuantumSunset(cross(cur), pid, "LAWS D-Day drill: freeze BN254 Groth16, unlock WOTS+ hash exit")
	if !IsQuantumSunset(pid) {
		t.Fatal("expected pool to be in Quantum Sunset mode")
	}

	// 5. After Quantum Sunset, both Deposit and BN254 Groth16 Withdraw are permanently frozen.
	testing.SetRealm(testing.NewUserRealm(depositor))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(NativeDenom, DefaultDenomination)))
	assertAborts(t, "Deposit frozen during Quantum Sunset", func() {
		Deposit(cross(cur), pid, testPoolCommitmentHex)
	})
	testing.SetOriginSend(nil)
	assertAborts(t, "BN254 Groth16 Withdraw frozen during Quantum Sunset", func() {
		Withdraw(cross(cur), pid, testPoolRootHex, testPoolNullifierHex, pqRecipient, relayer, fee, testPoolProofHex)
	})

	// 6. Mempool front-running attack during PQ exit: attacker swaps recipient while reusing WOTS+ sig -> BLOCKED!
	testing.SetRealm(testing.NewUserRealm(attacker))
	assertAborts(t, "PQ exit recipient front-run blocked by WOTS+", func() {
		EmergencyExitPQ(cross(cur), pid, nullifierHex, entropyHex, pubSeedHex, pkHashHex, merklePathHex, leafIdx, attacker, relayer, fee, wotsSigHex)
	})

	// 7. Relayer fee inflation attack during PQ exit -> BLOCKED by WOTS+!
	assertAborts(t, "PQ exit fee inflation blocked by WOTS+", func() {
		EmergencyExitPQ(cross(cur), pid, nullifierHex, entropyHex, pubSeedHex, pkHashHex, merklePathHex, leafIdx, pqRecipient, relayer, fee+5000, wotsSigHex)
	})

	// 8. Forged Merkle path -> BLOCKED by SHA-256 root check!
	badPathHex := "ff" + merklePathHex[2:]
	assertAborts(t, "PQ exit bad Merkle path blocked", func() {
		EmergencyExitPQ(cross(cur), pid, nullifierHex, entropyHex, pubSeedHex, pkHashHex, badPathHex, leafIdx, pqRecipient, relayer, fee, wotsSigHex)
	})

	// 8b. Out-of-bounds leafIndex -> BLOCKED before hashing!
	assertAborts(t, "PQ exit out-of-bounds leafIndex blocked", func() {
		EmergencyExitPQ(cross(cur), pid, nullifierHex, entropyHex, pubSeedHex, pkHashHex, merklePathHex, 99, pqRecipient, relayer, fee, wotsSigHex)
	})

	// 8c. Invalid non-empty relayer address even when fee == 0 -> BLOCKED!
	assertAborts(t, "PQ exit invalid relayer with zero fee blocked", func() {
		EmergencyExitPQ(cross(cur), pid, nullifierHex, entropyHex, pubSeedHex, pkHashHex, merklePathHex, leafIdx, pqRecipient, address("not-a-valid-g1"), 0, wotsSigHex)
	})

	// 9. Legitimate zero-BN254 / zero-secp256k1 EmergencyExitPQ relayed by relayer succeeds!
	ro := banker.NewReadonlyBanker()
	recipBefore := ro.GetCoin(pqRecipient, NativeDenom)
	relayerBefore := ro.GetCoin(relayer, NativeDenom)

	testing.SetRealm(testing.NewUserRealm(relayer))
	EmergencyExitPQ(cross(cur), pid, nullifierHex, entropyHex, pubSeedHex, pkHashHex, merklePathHex, leafIdx, pqRecipient, relayer, fee, wotsSigHex)

	if !IsNullifierSpent(pid, nulHashHex) {
		t.Fatal("nullifier must be marked spent after EmergencyExitPQ")
	}
	if got := ro.GetCoin(pqRecipient, NativeDenom) - recipBefore; got != DefaultDenomination-fee {
		t.Fatalf("PQ recipient payout mismatch: got %d, want %d", got, DefaultDenomination-fee)
	}
	if got := ro.GetCoin(relayer, NativeDenom) - relayerBefore; got != fee {
		t.Fatalf("PQ relayer fee mismatch: got %d, want %d", got, fee)
	}

	// 10. Replay of the same EmergencyExitPQ must abort (double-spend prevented).
	assertAborts(t, "PQ exit double-spend replay blocked", func() {
		EmergencyExitPQ(cross(cur), pid, nullifierHex, entropyHex, pubSeedHex, pkHashHex, merklePathHex, leafIdx, pqRecipient, relayer, fee, wotsSigHex)
	})

	// 11. Render shows QUANTUM SUNSET status and PQ exit counter.
	rendered := Render("")
	if !strings.Contains(rendered, "QUANTUM SUNSET (WOTS+ Only)") {
		t.Fatalf("expected QUANTUM SUNSET mode in Render:\n%s", rendered)
	}
}

func TestCrossEraDoubleSpendBlocked(cur realm, t *testing.T) {
	// Pool #1 had testPoolNullifierHex spent via BN254 Groth16 in TestV2Groth16ShieldedWithdraw.
	// Even after Quantum Sunset is activated on Pool #1, attempting to re-exit the same nullifier
	// via EmergencyExitPQ MUST abort because both eras share p.Nullifiers.
	guardian := DefaultGuardian
	testing.SetRealm(testing.NewUserRealm(guardian))
	ActivateQuantumSunset(cross(cur), 1, "cross-era nullifier test")

	// The raw nullifier used in `latent gen-vectors` for testPoolNullifierHex is 777777 (0x0bdde1).
	rawNullifierHex := "00000000000000000000000000000000000000000000000000000000000bdde1"
	dummy32 := "0000000000000000000000000000000000000000000000000000000000000001"
	dummyPath := strings.Repeat("00", DefaultTreeDepth*32)
	dummySig := strings.Repeat("00", wots.SigSize)

	assertAborts(t, "cross-era double-spend (Groth16 -> PQ exit) blocked", func() {
		EmergencyExitPQ(
			cross(cur),
			1,
			rawNullifierHex,
			dummy32,
			dummy32,
			dummy32,
			dummyPath,
			0,
			address(testPoolRecipientAddr),
			address(testPoolRelayerAddr),
			testPoolRelayerFee,
			dummySig,
		)
	})
}
