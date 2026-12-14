package p256

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"testing"
)

func mustDecodeHex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

// Official RFC 6979 §A.2.5 NIST P-256 SHA-256 test vector ("sample")
var (
	rfc6979PubX = mustDecodeHex("60fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb6")
	rfc6979PubY = mustDecodeHex("7903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299")
	rfc6979R    = mustDecodeHex("efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716")
	rfc6979S    = mustDecodeHex("f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8")

	// OpenSSL-generated keypair + verified low-S and high-S vectors
	vecPubX    = mustDecodeHex("ed36fc38318bb5292628ef4db2e7e51822b733539f989af6eefb8be85cdddd47")
	vecPubY    = mustDecodeHex("2bcbef2e6828b60dcfa227fb731d731c8c08def126347d6e9cc705be6833b853")
	vecLowHash = mustDecodeHex("9e5533baf379435d365e711fb86c1e0cb2f7ed1f122b550fc5eee9a038807e44")
	vecLowR    = mustDecodeHex("a4c192968432c6518a320fdf65b985c2aacd9cb2410e8a39354c5d6294812c6e")
	vecLowS    = mustDecodeHex("7cca69e0126d08fd6591e1a38bf53e9d9f68323083020ebf6d64e9fdcb9b7635")
	vecLowSAlt = mustDecodeHex("8335961eed92f7039a6e1e5c740ac1621d7ec87d24158fc58654e0c530c7af1c")

	vecHighHash = mustDecodeHex("867696ea6a8950c7143cd051f9d79a62c9c656d0c39b3afe5d2735181fc88ca5")
	vecHighR    = mustDecodeHex("b670acb797dceb5bb1ade6925c3f898977e961dabea43b06e4f285e07f5eac94")
	vecHighS    = mustDecodeHex("a117876e296a496938d7490f4a2b2a0088da3b15ff642a3cb37f34c39a86152e")
	vecHighSNrm = mustDecodeHex("5ee87890d695b697c728b6f0b5d4d5ff340cbf97a7b37448403a95ff61dd1023")
)

func TestFieldBoundaryCarries(t *testing.T) {
	// p - 1
	pMinus1, ok := feFromBytesStrict(mustDecodeHex("ffffffff00000001000000000000000000000000fffffffffffffffffffffffe"))
	if !ok {
		t.Fatalf("p-1 should decode")
	}
	one := fe{1}
	zero := fe{}
	var out fe

	// (p - 1) + 1 == 0 mod p
	feAdd(&out, &pMinus1, &one)
	if !feIsZero(&out) {
		t.Fatalf("(p-1)+1 != 0")
	}
	// 0 - 1 == p - 1 mod p
	feSub(&out, &zero, &one)
	if !feEqual(&out, &pMinus1) {
		t.Fatalf("0-1 != p-1")
	}
	// (p - 1) * (p - 1) == 1 mod p
	feMul(&out, &pMinus1, &pMinus1)
	if !feEqual(&out, &one) {
		t.Fatalf("(p-1)^2 != 1 via feMul")
	}
	// (p - 1)^2 via native crypto/modexp feSqr == 1 mod p
	buf := make([]byte, 32)
	feSqr(&out, &pMinus1, buf)
	if !feEqual(&out, &one) {
		t.Fatalf("(p-1)^2 != 1 via feSqr")
	}
	// Non-canonical p must be rejected
	if _, ok := feFromBytesStrict(p256PBytes); ok {
		t.Fatalf("p itself must be rejected as non-canonical")
	}
}

func TestIsOnCurveAndParseUncompressed(t *testing.T) {
	if !IsOnCurve(rfc6979PubX, rfc6979PubY) {
		t.Fatalf("valid RFC 6979 pubkey rejected")
	}
	// Generator G must be on curve
	gx := make([]byte, 32)
	gy := make([]byte, 32)
	feToBytes(&oddG[0].x, gx)
	feToBytes(&oddG[0].y, gy)
	if !IsOnCurve(gx, gy) {
		t.Fatalf("generator G rejected")
	}
	// Point at infinity (0, 0) must be rejected
	if IsOnCurve(zero32, zero32) {
		t.Fatalf("point at infinity accepted")
	}
	// Off-curve point (flip LSB of Y) must be rejected
	badY := append([]byte(nil), rfc6979PubY...)
	badY[31] ^= 1
	if IsOnCurve(rfc6979PubX, badY) {
		t.Fatalf("off-curve point accepted")
	}
	// x == p must be rejected
	if IsOnCurve(p256PBytes, rfc6979PubY) {
		t.Fatalf("x == p accepted")
	}
	// ParseUncompressedPubKey valid 0x04 || X || Y
	raw := make([]byte, 65)
	raw[0] = 0x04
	copy(raw[1:33], vecPubX)
	copy(raw[33:65], vecPubY)
	px, py, err := ParseUncompressedPubKey(raw)
	if err != nil || !bytes.Equal(px, vecPubX) || !bytes.Equal(py, vecPubY) {
		t.Fatalf("ParseUncompressedPubKey failed: %v", err)
	}
	// Compressed prefix 0x02 must fail
	raw[0] = 0x02
	if _, _, err := ParseUncompressedPubKey(raw); err == nil {
		t.Fatalf("compressed key prefix 0x02 should be rejected")
	}
	// Truncated key must fail
	if _, _, err := ParseUncompressedPubKey(raw[:64]); err == nil {
		t.Fatalf("64-byte key should be rejected")
	}
}

func TestRFC6979OfficialVector(t *testing.T) {
	digest := sha256.Sum256([]byte("sample"))
	// Note: RFC 6979 vector has high-S (0xf7cb... > n/2)
	if !Verify(rfc6979PubX, rfc6979PubY, digest[:], rfc6979R, rfc6979S) {
		t.Fatalf("RFC 6979 §A.2.5 valid signature failed Verify")
	}
	// VerifyLowS MUST reject high-S
	if VerifyLowS(rfc6979PubX, rfc6979PubY, digest[:], rfc6979R, rfc6979S) {
		t.Fatalf("VerifyLowS must reject high-S RFC 6979 signature")
	}
	// Normalized low-S MUST pass VerifyLowS
	lowS := NormalizeLowS(rfc6979S)
	if !IsLowS(lowS) {
		t.Fatalf("NormalizeLowS did not produce low-S")
	}
	if !VerifyLowS(rfc6979PubX, rfc6979PubY, digest[:], rfc6979R, lowS) {
		t.Fatalf("VerifyLowS failed on normalized RFC 6979 signature")
	}
}

func TestVerifyAndCombLowS(t *testing.T) {
	tbl, err := PrecomputeComb(vecPubX, vecPubY)
	if err != nil {
		t.Fatalf("PrecomputeComb failed: %v", err)
	}
	// Low-S vector passes both stateless and Comb
	if !VerifyLowS(vecPubX, vecPubY, vecLowHash, vecLowR, vecLowS) {
		t.Fatalf("VerifyLowS failed on valid low-S vector")
	}
	if !VerifyCombLowS(tbl, vecLowHash, vecLowR, vecLowS) {
		t.Fatalf("VerifyCombLowS failed on valid low-S vector")
	}
	// Malleated high-S (n - s) passes Verify/VerifyComb, REJECTED by VerifyLowS/VerifyCombLowS
	if !VerifyComb(tbl, vecLowHash, vecLowR, vecLowSAlt) {
		t.Fatalf("VerifyComb should accept valid high-S")
	}
	if VerifyCombLowS(tbl, vecLowHash, vecLowR, vecLowSAlt) {
		t.Fatalf("VerifyCombLowS MUST reject malleated high-S")
	}
	// High-S vector normalized passes VerifyCombLowS
	if !bytes.Equal(NormalizeLowS(vecHighS), vecHighSNrm) {
		t.Fatalf("NormalizeLowS mismatch")
	}
	if VerifyLowS(vecPubX, vecPubY, vecHighHash, vecHighR, vecHighS) {
		t.Fatalf("VerifyLowS MUST reject high-S")
	}
	if !VerifyCombLowS(tbl, vecHighHash, vecHighR, vecHighSNrm) {
		t.Fatalf("VerifyCombLowS failed on normalized high-S vector")
	}
}

func TestWycheproofAdversarialRejections(t *testing.T) {
	tbl, err := PrecomputeComb(vecPubX, vecPubY)
	if err != nil {
		t.Fatalf("PrecomputeComb failed: %v", err)
	}

	// 1. r == 0 or s == 0
	if Verify(vecPubX, vecPubY, vecLowHash, zero32, vecLowS) {
		t.Fatalf("r == 0 accepted")
	}
	if Verify(vecPubX, vecPubY, vecLowHash, vecLowR, zero32) {
		t.Fatalf("s == 0 accepted")
	}
	if VerifyComb(tbl, vecLowHash, zero32, vecLowS) {
		t.Fatalf("Comb r == 0 accepted")
	}

	// 2. r == n or s == n or r > n
	if Verify(vecPubX, vecPubY, vecLowHash, p256NBytes, vecLowS) {
		t.Fatalf("r == n accepted")
	}
	if Verify(vecPubX, vecPubY, vecLowHash, vecLowR, p256NBytes) {
		t.Fatalf("s == n accepted")
	}
	rOverN := append([]byte(nil), p256NBytes...)
	rOverN[31]++
	if Verify(vecPubX, vecPubY, vecLowHash, rOverN, vecLowS) {
		t.Fatalf("r > n accepted")
	}

	// 3. 1-bit flipped msgHash, r, s
	badHash := append([]byte(nil), vecLowHash...)
	badHash[0] ^= 0x80
	if VerifyCombLowS(tbl, badHash, vecLowR, vecLowS) {
		t.Fatalf("bit-flipped hash accepted")
	}
	badR := append([]byte(nil), vecLowR...)
	badR[15] ^= 0x01
	if VerifyCombLowS(tbl, vecLowHash, badR, vecLowS) {
		t.Fatalf("bit-flipped r accepted")
	}
	badS := append([]byte(nil), vecLowS...)
	badS[31] ^= 0x01
	if VerifyCombLowS(tbl, vecLowHash, vecLowR, badS) {
		t.Fatalf("bit-flipped s accepted")
	}

	// 4. Wrong public key
	if Verify(rfc6979PubX, rfc6979PubY, vecLowHash, vecLowR, vecLowS) {
		t.Fatalf("wrong pubkey accepted")
	}

	// 5. Wrong input lengths & nil CombTable
	if Verify(vecPubX[:31], vecPubY, vecLowHash, vecLowR, vecLowS) {
		t.Fatalf("short pubX accepted")
	}
	if Verify(vecPubX, vecPubY, vecLowHash[:31], vecLowR, vecLowS) {
		t.Fatalf("short msgHash accepted")
	}
	if VerifyComb(nil, vecLowHash, vecLowR, vecLowS) {
		t.Fatalf("nil CombTable accepted")
	}
	if VerifyComb(&CombTable{}, vecLowHash, vecLowR, vecLowS) {
		t.Fatalf("zero CombTable accepted")
	}

	// 6. PrecomputeComb rejects off-curve key
	badY := append([]byte(nil), vecPubY...)
	badY[0] ^= 0x01
	if _, err := PrecomputeComb(vecPubX, badY); err == nil {
		t.Fatalf("PrecomputeComb accepted off-curve key")
	}
}
