package wots

import (
	"encoding/hex"
	"testing"
)

func TestWOTSDualHashSignAndVerify(t *testing.T) {
	var skSeed, pubSeed [32]byte
	skSeed[31] = 0x42
	pubSeed[31] = 0x99

	pkHash := DerivePublicKeyHash(skSeed, pubSeed)
	msg := []byte("latent-pq-exit-v1|pool:1|recipient:g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv|fee:10000")

	sig := Sign(skSeed, pubSeed, msg)
	if len(sig) != SigSize {
		t.Fatalf("unexpected signature length: got %d, want %d", len(sig), SigSize)
	}

	if !Verify(pkHash, pubSeed, msg, sig) {
		t.Fatal("valid WOTS+ dual-hash signature failed verification")
	}
	t.Logf("WOTS+ PKHash: %s", hex.EncodeToString(pkHash[:]))
}

func TestWOTSAdversarialRejections(t *testing.T) {
	var skSeed, pubSeed [32]byte
	skSeed[0] = 0x11
	skSeed[31] = 0x22
	pubSeed[0] = 0x33
	pubSeed[31] = 0x44

	pkHash := DerivePublicKeyHash(skSeed, pubSeed)
	msg := []byte("latent-pq-exit-v1|recipient:g1alice|fee:10000")
	sig := Sign(skSeed, pubSeed, msg)

	// 1. Tampered message (front-run recipient substitution) must fail.
	if Verify(pkHash, pubSeed, []byte("latent-pq-exit-v1|recipient:g1attacker|fee:10000"), sig) {
		t.Fatal("tampered message unexpectedly passed WOTS+ verification")
	}

	// 2. 1-bit flip in signature must fail.
	badSig := make([]byte, len(sig))
	copy(badSig, sig)
	badSig[len(badSig)-1] ^= 0x01
	if Verify(pkHash, pubSeed, msg, badSig) {
		t.Fatal("1-bit flipped signature unexpectedly passed verification")
	}

	// 3. Wrong public key hash must fail.
	badPK := pkHash
	badPK[0] ^= 0x80
	if Verify(badPK, pubSeed, msg, sig) {
		t.Fatal("wrong public key hash unexpectedly passed verification")
	}

	// 4. Wrong pubSeed must fail.
	badSeed := pubSeed
	badSeed[15] ^= 0x04
	if Verify(pkHash, badSeed, msg, sig) {
		t.Fatal("wrong pubSeed unexpectedly passed verification")
	}

	// 5. Truncated or oversized signature must fail.
	if Verify(pkHash, pubSeed, msg, sig[:SigSize-1]) {
		t.Fatal("truncated signature unexpectedly passed verification")
	}
	if Verify(pkHash, pubSeed, msg, append(sig, 0x00)) {
		t.Fatal("oversized signature unexpectedly passed verification")
	}
}
