package btcspv

import (
	"encoding/hex"
	"testing"
)

func mustRaw(t *testing.T, s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		t.Fatalf("bad hex: %v", err)
	}
	return b
}

func fixture(t *testing.T, height uint64) fixtureHeader {
	for _, f := range fixtureHeaders {
		if f.height == height {
			return f
		}
	}
	t.Fatalf("no fixture for height %d", height)
	return fixtureHeader{}
}

func TestRealHeadersHashAndPoW(t *testing.T) {
	p := Mainnet()
	for _, f := range fixtureHeaders {
		h, err := ParseHeader(mustRaw(t, f.raw))
		if err != nil {
			t.Fatalf("%d: parse: %v", f.height, err)
		}
		if got := h.Hash.Hex(); got != f.hash {
			t.Fatalf("%d: hash %s, want %s", f.height, got, f.hash)
		}
		if err := CheckProofOfWork(h, p); err != nil {
			t.Fatalf("%d: pow: %v", f.height, err)
		}
	}
}

func TestTamperedHeaderFailsPoW(t *testing.T) {
	raw := mustRaw(t, fixtureHeaders[0].raw)
	raw[76] ^= 0x01 // flip a nonce bit
	h, _ := ParseHeader(raw)
	if err := CheckProofOfWork(h, Mainnet()); err != ErrInsufficient {
		t.Fatalf("want ErrInsufficient, got %v", err)
	}
}

func TestCompactRoundTrip(t *testing.T) {
	for _, bits := range []uint32{0x1d00ffff, 0x17021673, 0x1701f0a3, 0x1b0404cb, 0x05009234} {
		target, err := CompactToTarget(bits)
		if err != nil {
			t.Fatalf("%08x: %v", bits, err)
		}
		if got := TargetToCompact(target); got != bits {
			t.Fatalf("%08x round-trips to %08x", bits, got)
		}
	}
	if _, err := CompactToTarget(0x04923456); err != ErrBadBits {
		t.Fatalf("negative compact accepted")
	}
	if _, err := CompactToTarget(0xff123456); err != ErrBadBits {
		t.Fatalf("overflowing compact accepted")
	}
}

func TestGenesisWork(t *testing.T) {
	// Work for the genesis target 0x1d00ffff is 0x100010001 (Bitcoin Core).
	w, err := WorkForBits(0x1d00ffff)
	if err != nil {
		t.Fatal(err)
	}
	if got := w.Uint64(); got != 0x100010001 {
		t.Fatalf("work %x, want 100010001", got)
	}
}

func TestRealRetarget(t *testing.T) {
	start := uint64(fixturePeriodStart)
	first, _ := ParseHeader(mustRaw(t, fixture(t, start).raw))
	last, _ := ParseHeader(mustRaw(t, fixture(t, start+2015).raw))
	next, _ := ParseHeader(mustRaw(t, fixture(t, start+2016).raw))
	got, err := NextBits(last.Bits, first.Time, last.Time, Mainnet())
	if err != nil {
		t.Fatal(err)
	}
	if got != next.Bits {
		t.Fatalf("retarget %08x, want %08x", got, next.Bits)
	}
}

func TestRealMerkleProof(t *testing.T) {
	block, _ := ParseHeader(mustRaw(t, fixture(t, fixtureMerkle.height).raw))
	txid, err := HashFromHex(fixtureMerkle.txid)
	if err != nil {
		t.Fatal(err)
	}
	var sibs []Hash
	for _, m := range fixtureMerkle.merkle {
		h, err := HashFromHex(m)
		if err != nil {
			t.Fatal(err)
		}
		sibs = append(sibs, h)
	}
	if !VerifyMerkle(txid, block.MerkleRoot, sibs, fixtureMerkle.pos) {
		t.Fatal("real proof rejected")
	}
	if VerifyMerkle(txid, block.MerkleRoot, sibs, fixtureMerkle.pos+1) {
		t.Fatal("proof accepted at wrong position")
	}
	if VerifyMerkle(txid, block.MerkleRoot, sibs[:len(sibs)-1], fixtureMerkle.pos) {
		t.Fatal("truncated proof accepted")
	}
}
