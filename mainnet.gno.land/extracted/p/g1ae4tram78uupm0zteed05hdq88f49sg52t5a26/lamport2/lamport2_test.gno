package lamport2

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/bip32proof"
)

// Two signers: gsig has real keys at leaves 0, 1, 5; gother is an unrelated key set.
var (
	gsig   = newSigner("setup", 0, 1, 5)
	gother = newSigner("other", 5)
	gmsg   = []byte("hello")
	gproof = gsig.Sign(gmsg, 5)
)

func mustOK(t *testing.T, err error, what string) {
	if err != nil {
		t.Fatal(what + ": unexpected error: " + err.Error())
	}
}

func mustErr(t *testing.T, err error, what string) {
	if err == nil {
		t.Fatal(what + ": expected an error")
	}
}

func TestSizes(t *testing.T) {
	if SigLen != 8192 || OtherLen != 8192 || PathLen != 192 || TreeLen != 16576 || ProofLen != 33152 || len(gproof) != ProofLen {
		t.Fatal("proof layout constants")
	}
}

func TestSignAndCheck(t *testing.T) {
	mustOK(t, Check(gmsg, 5, gproof, gsig.rootSha, gsig.rootKec), "valid proof")
	if !Verify(gmsg, 5, gproof, gsig.rootSha, gsig.rootKec) {
		t.Fatal("Verify")
	}
	// leaf 0 and 1 work too, and the same signer can sign different messages with different leaves
	p0 := gsig.Sign([]byte("another message"), 0)
	mustOK(t, Check([]byte("another message"), 0, p0, gsig.rootSha, gsig.rootKec), "leaf 0")
	// the empty message and a long message sign fine
	pe := gsig.Sign(nil, 1)
	mustOK(t, Check(nil, 1, pe, gsig.rootSha, gsig.rootKec), "empty message")
	long := []byte(strings.Repeat("m", 5000))
	pl := gsig.Sign(long, 1)
	mustOK(t, Check(long, 1, pl, gsig.rootSha, gsig.rootKec), "long message")
}

func TestWrongInputsRejected(t *testing.T) {
	mustErr(t, Check([]byte("hellp"), 5, gproof, gsig.rootSha, gsig.rootKec), "other message")
	mustErr(t, Check(append(append([]byte(nil), gmsg...), 0), 5, gproof, gsig.rootSha, gsig.rootKec), "message plus a byte")
	mustErr(t, Check(gmsg, 4, gproof, gsig.rootSha, gsig.rootKec), "other leaf")
	mustErr(t, Check(gmsg, 0, gproof, gsig.rootSha, gsig.rootKec), "leaf 0 with leaf 5 proof")
	mustErr(t, Check(gmsg, 5, gproof, gother.rootSha, gother.rootKec), "other roots")
	mustErr(t, Check(gmsg, 5, gproof, gsig.rootKec, gsig.rootSha), "roots swapped")
	mustErr(t, Check(gmsg, 5, gproof, gother.rootSha, gsig.rootKec), "sha root of another key set")
	mustErr(t, Check(gmsg, 5, gproof, gsig.rootSha, gother.rootKec), "kec root of another key set")
}

func TestMalformedNeverPanics(t *testing.T) {
	mustErr(t, Check(gmsg, -1, gproof, gsig.rootSha, gsig.rootKec), "leaf -1")
	mustErr(t, Check(gmsg, 64, gproof, gsig.rootSha, gsig.rootKec), "leaf 64")
	mustErr(t, Check(gmsg, 1<<40, gproof, gsig.rootSha, gsig.rootKec), "huge leaf")
	mustErr(t, Check(gmsg, 5, nil, gsig.rootSha, gsig.rootKec), "nil proof")
	mustErr(t, Check(gmsg, 5, []byte{}, gsig.rootSha, gsig.rootKec), "empty proof")
	mustErr(t, Check(gmsg, 5, gproof[:ProofLen-1], gsig.rootSha, gsig.rootKec), "short proof")
	mustErr(t, Check(gmsg, 5, append(append([]byte(nil), gproof...), 0), gsig.rootSha, gsig.rootKec), "long proof")
	mustErr(t, Check(gmsg, 5, gproof, nil, gsig.rootKec), "nil sha root")
	mustErr(t, Check(gmsg, 5, gproof, gsig.rootSha, nil), "nil kec root")
	mustErr(t, Check(gmsg, 5, gproof, gsig.rootSha[:31], gsig.rootKec), "short root")
	mustErr(t, Check(gmsg, 5, gproof, gsig.rootSha, append(append([]byte(nil), gsig.rootKec...), 0)), "long root")
	mustErr(t, Check(gmsg, 5, make([]byte, ProofLen), gsig.rootSha, gsig.rootKec), "all-zero proof")
	if Verify(gmsg, 5, nil, nil, nil) {
		t.Fatal("Verify on nothing")
	}
}

// Every region of the proof is covered: flipping one bit anywhere makes it fail.
func TestEveryRegionIsCovered(t *testing.T) {
	positions := []int{
		0, 31, 4096, 8191, // SHA sig
		8192, 12000, 16383, // SHA other
		16384, 16400, 16575, // SHA path
		16576, 20000, 24767, // Keccak sig
		24768, 30000, 32959, // Keccak other
		32960, 33100, 33151, // Keccak path
	}
	for _, pos := range positions {
		for _, bit := range []byte{0x01, 0x80} {
			bad := append([]byte(nil), gproof...)
			bad[pos] ^= bit
			if Verify(gmsg, 5, bad, gsig.rootSha, gsig.rootKec) {
				t.Fatal("tampered proof accepted at byte " + itoa(pos))
			}
		}
	}
}

// Both trees must verify: a perfect SHA-256 tree with a broken Keccak-256 tree fails, and the other way round.
func TestBothTreesRequired(t *testing.T) {
	forged := append([]byte(nil), gproof...)
	copy(forged[TreeLen:], make([]byte, TreeLen)) // zero the Keccak half
	mustErr(t, Check(gmsg, 5, forged, gsig.rootSha, gsig.rootKec), "keccak half zeroed")
	forged = append([]byte(nil), gproof...)
	copy(forged[:TreeLen], make([]byte, TreeLen)) // zero the SHA half
	mustErr(t, Check(gmsg, 5, forged, gsig.rootSha, gsig.rootKec), "sha half zeroed")
	// the halves are not interchangeable: the same proof halves swapped
	swapped := append(append([]byte(nil), gproof[TreeLen:]...), gproof[:TreeLen]...)
	mustErr(t, Check(gmsg, 5, swapped, gsig.rootSha, gsig.rootKec), "halves swapped")
	// a proof of another key set in one half only
	po := gother.Sign(gmsg, 5)
	mixed := append(append([]byte(nil), gproof[:TreeLen]...), po[TreeLen:]...)
	mustErr(t, Check(gmsg, 5, mixed, gsig.rootSha, gsig.rootKec), "keccak half of another key")
	mixed = append(append([]byte(nil), po[:TreeLen]...), gproof[TreeLen:]...)
	mustErr(t, Check(gmsg, 5, mixed, gsig.rootSha, gsig.rootKec), "sha half of another key")
	// each half verifies on its own in the matching tree (the test signer is sound)
	if err := verifyTree(false, Hash(false, gmsg), 5, gproof[:TreeLen], gsig.rootSha); err != nil {
		t.Fatal("sha half alone")
	}
	if err := verifyTree(true, Hash(true, gmsg), 5, gproof[TreeLen:], gsig.rootKec); err != nil {
		t.Fatal("keccak half alone")
	}
	// and a half is not valid in the other tree's hash
	if err := verifyTree(true, Hash(true, gmsg), 5, gproof[:TreeLen], gsig.rootKec); err == nil {
		t.Fatal("sha half must not verify as keccak")
	}
}

// One-time use means two different messages with one leaf leak the key: the signer
// must never do it. This test only documents that the verifier itself is stateless.
func TestVerifierIsStateless(t *testing.T) {
	for i := 0; i < 3; i++ {
		mustOK(t, Check(gmsg, 5, gproof, gsig.rootSha, gsig.rootKec), "verify again")
	}
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	s := ""
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}

// ---- vectors from the Go tool (tools/rescue), an independent implementation ----

func TestVectorFromGoTool(t *testing.T) {
	proof, err := base64.StdEncoding.DecodeString(lvProofB64)
	if err != nil || len(proof) != ProofLen {
		t.Fatal("vector proof decode")
	}
	sum := sha256.Sum256(proof)
	if hex.EncodeToString(sum[:]) != lvProofSha256 {
		t.Fatal("vector proof digest")
	}
	rs, _ := hex.DecodeString(lvRootSha)
	rk, _ := hex.DecodeString(lvRootKec)
	mustOK(t, Check([]byte(lvMsg), lvLeaf, proof, rs, rk), "Go-made proof verifies in Gno")
	// and no other leaf, message or root accepts it
	mustErr(t, Check([]byte(lvMsg), lvLeaf+1, proof, rs, rk), "other leaf")
	mustErr(t, Check([]byte(lvMsg+"!"), lvLeaf, proof, rs, rk), "other message")
	mustErr(t, Check([]byte(lvMsg), lvLeaf, proof, gsig.rootSha, gsig.rootKec), "other roots")
	bad := append([]byte(nil), proof...)
	bad[777] ^= 1
	mustErr(t, Check([]byte(lvMsg), lvLeaf, bad, rs, rk), "tampered vector")
}

// The key derivation of the spec, computed here with HMAC-SHA512 from bip32proof, equals the Go tool's.
func TestVectorDerivationMatchesGo(t *testing.T) {
	seed, _ := hex.DecodeString(lvSeed)
	if len(seed) != 64 {
		t.Fatal("seed length")
	}
	check := func(tree string, kec bool, leaf, el int, wantSec, wantEl string) {
		m := bip32proof.HmacSHA512(seed, []byte("coalmine/v4/"+lvAddr+"/"+itoa(lvEpoch)+"/"+tree+"/"+itoa(leaf)+"/"+itoa(el)))
		sec := m[:32]
		if hex.EncodeToString(sec) != wantSec {
			t.Fatal("secret " + tree + "/" + itoa(leaf) + "/" + itoa(el))
		}
		if hex.EncodeToString(Element(kec, sec)) != wantEl {
			t.Fatal("element " + tree + "/" + itoa(leaf) + "/" + itoa(el))
		}
	}
	check("sha256", false, 0, 0, lvSec_sha256_0_0, lvSec_sha256_0_0El)
	check("sha256", false, 7, 301, lvSec_sha256_7_301, lvSec_sha256_7_301El)
	check("keccak256", true, 63, 511, lvSec_keccak256_63_511, lvSec_keccak256_63_511El)
	check("keccak256", true, 37, 2, lvSec_keccak256_37_2, lvSec_keccak256_37_2El)
}

func TestGasCheck(t *testing.T) {
	if err := Check(gmsg, 5, gproof, gsig.rootSha, gsig.rootKec); err != nil {
		t.Fatal(err.Error())
	}
}
