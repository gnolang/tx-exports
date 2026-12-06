package p256

import (
	"crypto/sha256"
	"encoding/hex"
	"testing"
)

func mustHex(t *testing.T, s string) []byte {
	t.Helper()
	b, err := hex.DecodeString(s)
	if err != nil {
		t.Fatalf("bad hex %s: %v", s, err)
	}
	return b
}

func TestFieldModExpMulAndInv(t *testing.T) {
	a, _ := u256FromBytes(mustHex(t, "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6"))
	inv := feInv(a)
	prod := feMul(a, inv)
	if prod != feOne {
		t.Fatalf("a * a^-1 != 1: %v", prod)
	}
	// Verify squaring equals self-multiplication
	sq := feSquare(a)
	mul := feMul(a, a)
	if sq != mul {
		t.Fatalf("feSquare != feMul(a, a)")
	}
}

func TestRFC6979OfficialVector(t *testing.T) {
	qx := mustHex(t, "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6")
	qy := mustHex(t, "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299")
	r := mustHex(t, "EFD48B2AACB6A8FD1140DD9CD45E81D69D2C877B56AAF991C34D0EA84EAF3716")
	s := mustHex(t, "F7CB1C942D657C41D436C7A1B6E29F65F3E900DBB9AFF4064DC4AB2F843ACDA8")
	digest := sha256.Sum256([]byte("sample"))

	if !Verify(qx, qy, digest[:], r, s) {
		t.Fatalf("RFC 6979 P-256 official vector failed")
	}
	if IsLowS(s) {
		t.Fatalf("expected sample s to be high-S")
	}
	if VerifyLowS(qx, qy, digest[:], r, s) {
		t.Fatalf("VerifyLowS must reject high-S signature")
	}
	lowS, ok := NormalizeS(s)
	if !ok || !VerifyLowS(qx, qy, digest[:], r, lowS) {
		t.Fatalf("VerifyLowS failed on normalized low-S signature")
	}
}

func TestRFC6979SecondVector(t *testing.T) {
	qx := mustHex(t, "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6")
	qy := mustHex(t, "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299")
	r := mustHex(t, "F1ABB023518351CD71D881567B1EA663ED3EFCF6C5132B354F28D3B0B7D38367")
	s := mustHex(t, "019F4113742A2B14BD25926B49C649155F267E60D3814B4C0CC84250E46F0083")
	digest := sha256.Sum256([]byte("test"))

	if !VerifyLowS(qx, qy, digest[:], r, s) {
		t.Fatalf("RFC 6979 second P-256 vector failed")
	}
}

func TestDigestGreaterThanOrderN(t *testing.T) {
	// Exercise the z >= N branch (subRaw reduction) in both Verify and VerifyWithComb.
	// Use Q = G (d = 1), k = 2 -> R = 2G, r = (2G).x, z = N + 5 (so z mod N = 5),
	// s = k^-1 * (z + r*d) mod N.
	gx := u256ToBytes(gxStd)
	gy := u256ToBytes(gyStd)
	twoG := doubleJacobian(jPoint{x: gxStd, y: gyStd, z: feOne})
	zInv := feInv(twoG.z)
	rLimb := feMul(twoG.x, feSquare(zInv))
	if u256Cmp(rLimb, nLimbs) >= 0 {
		rLimb = subRaw(rLimb, nLimbs)
	}
	// Construct 32-byte digest = N + 5 (strictly >= N and < 2^256)
	zVal := nLimbs
	zVal[0] += 5
	zModN := u256{5, 0, 0, 0}
	// s = 2^-1 * (5 + r) mod N
	kInv, ok := scalarInvModN(u256{2, 0, 0, 0})
	if !ok {
		t.Fatalf("scalarInvModN(2) failed")
	}
	sum := scalarMulModN(u256{1, 0, 0, 0}, zModN)
	// Add rLimb + 5 mod N via (rLimb + 5)
	zPlusR := addModN(sum, rLimb)
	sLimb := scalarMulModN(kInv, zPlusR)

	digest := u256ToBytes(zVal)
	rBytes := u256ToBytes(rLimb)
	sBytes := u256ToBytes(sLimb)

	if !Verify(gx, gy, digest, rBytes, sBytes) {
		t.Fatalf("Verify failed for digest >= N with Q == G")
	}
	tbl, ok := BuildCombTable(gx, gy)
	if !ok {
		t.Fatalf("BuildCombTable(G) failed")
	}
	if !VerifyWithComb(tbl, digest, rBytes, sBytes) {
		t.Fatalf("VerifyWithComb failed for digest >= N with Q == G")
	}
}

func TestEdgePublicKeyNegG(t *testing.T) {
	// Q = -G (d = N - 1) tests the hasGQ == false branch in shamirMultX (G + (-G) = O).
	gx := u256ToBytes(gxStd)
	negGy := feSub(u256{}, gyStd)
	negGyBytes := u256ToBytes(negGy)
	if !IsOnCurveBytes(gx, negGyBytes) {
		t.Fatalf("-G must be on curve")
	}

	// Sign with d = N-1, k = 2 -> R = 2G, r = (2G).x, z = 7, s = 2^-1 * (7 - r) mod N
	twoG := doubleJacobian(jPoint{x: gxStd, y: gyStd, z: feOne})
	zInv := feInv(twoG.z)
	rLimb := feMul(twoG.x, feSquare(zInv))
	if u256Cmp(rLimb, nLimbs) >= 0 {
		rLimb = subRaw(rLimb, nLimbs)
	}
	negR := scalarSubN(rLimb)
	zVal := u256{7, 0, 0, 0}
	// Wait: avoid blank identifier on 2-return in Gno if needed
	kInv, okInv := scalarInvModN(u256{2, 0, 0, 0})
	if !okInv {
		t.Fatalf("scalarInvModN(2) failed")
	}
	sLimb := scalarMulModN(kInv, addModN(zVal, negR))

	if !Verify(gx, negGyBytes, u256ToBytes(zVal), u256ToBytes(rLimb), u256ToBytes(sLimb)) {
		t.Fatalf("Verify failed for Q == -G")
	}
	tbl, ok := BuildCombTable(gx, negGyBytes)
	if !ok {
		t.Fatalf("BuildCombTable(-G) failed")
	}
	if !VerifyWithComb(tbl, u256ToBytes(zVal), u256ToBytes(rLimb), u256ToBytes(sLimb)) {
		t.Fatalf("VerifyWithComb failed for Q == -G")
	}
}

func TestWycheproofScalarAndCurveRejections(t *testing.T) {
	qx := mustHex(t, "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6")
	qy := mustHex(t, "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299")
	r := mustHex(t, "F1ABB023518351CD71D881567B1EA663ED3EFCF6C5132B354F28D3B0B7D38367")
	s := mustHex(t, "019F4113742A2B14BD25926B49C649155F267E60D3814B4C0CC84250E46F0083")
	digest := sha256.Sum256([]byte("test"))
	zero := make([]byte, 32)
	nMinus1 := u256ToBytes(subRaw(nLimbs, u256{1, 0, 0, 0}))
	primeBytes := u256ToBytes(pLimbs)

	badDigest := sha256.Sum256([]byte("tampered"))
	if Verify(qx, qy, badDigest[:], r, s) {
		t.Fatalf("accepted tampered digest")
	}
	if Verify(qx, qy, digest[:31], r, s) {
		t.Fatalf("accepted short digest")
	}
	if Verify(qx, qy, digest[:], zero, s) || Verify(qx, qy, digest[:], r, zero) {
		t.Fatalf("accepted zero r or s")
	}
	if Verify(qx, qy, digest[:], nBytes, s) || Verify(qx, qy, digest[:], r, nBytes) {
		t.Fatalf("accepted r = N or s = N")
	}
	if Verify(qx, qy, digest[:], nMinus1, s) || Verify(qx, qy, digest[:], r, nMinus1) {
		t.Fatalf("accepted bogus r = N-1 or s = N-1")
	}
	badQy := append([]byte(nil), qy...)
	badQy[31] ^= 0x01
	if Verify(qx, badQy, digest[:], r, s) {
		t.Fatalf("accepted off-curve public key")
	}
	if IsOnCurveBytes(zero, zero) {
		t.Fatalf("point at infinity accepted")
	}
	if IsOnCurveBytes(primeBytes, qy) || IsOnCurveBytes(qx, primeBytes) {
		t.Fatalf("coordinate >= P accepted")
	}
	if IsLowS(zero) || IsLowS(nBytes) {
		t.Fatalf("IsLowS accepted 0 or N")
	}
	if _, okNorm := NormalizeS(zero); okNorm {
		t.Fatalf("NormalizeS accepted 0")
	}
}

func TestParseUncompressedPubKeyAdversarial(t *testing.T) {
	pubHex := "0460FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB67903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299"
	raw := mustHex(t, pubHex)
	pk, ok := ParseUncompressedPubKey(raw)
	if !ok || pk == nil {
		t.Fatalf("valid 65-byte SEC1 pubkey rejected")
	}
	if pk64, ok64 := ParseUncompressedPubKey(raw[1:]); !ok64 || pk64 == nil {
		t.Fatalf("valid 64-byte raw pubkey rejected")
	}
	// Wrong prefix (0x02 compressed)
	badPrefix := append([]byte(nil), raw...)
	badPrefix[0] = 0x02
	if _, okBad := ParseUncompressedPubKey(badPrefix); okBad {
		t.Fatalf("wrong SEC1 prefix 0x02 accepted")
	}
	// Truncated
	if _, okTrunc := ParseUncompressedPubKey(raw[:63]); okTrunc {
		t.Fatalf("truncated pubkey accepted")
	}
}

func TestParseDERAdversarialAndVerifyDER(t *testing.T) {
	qx := mustHex(t, "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6")
	qy := mustHex(t, "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299")
	digest := sha256.Sum256([]byte("test"))
	derHex := "3045" +
		"022100f1abb023518351cd71d881567b1ea663ed3efcf6c5132b354f28d3b0b7d38367" +
		"0220019f4113742a2b14bd25926b49c649155f267e60d3814b4c0cc84250e46f0083"

	if !VerifyDER(qx, qy, digest[:], mustHex(t, derHex)) {
		t.Fatalf("VerifyDER failed on valid WebAuthn DER signature")
	}
	if !VerifyDERLowS(qx, qy, digest[:], mustHex(t, derHex)) {
		t.Fatalf("VerifyDERLowS failed on valid low-S DER signature")
	}
	// Trailing byte
	if _, _, ok := ParseDERSignature(mustHex(t, derHex+"00")); ok {
		t.Fatalf("DER trailing byte accepted")
	}
	// Wrong outer tag (0x31 instead of 0x30)
	if _, _, ok := ParseDERSignature(mustHex(t, "3145"+derHex[4:])); ok {
		t.Fatalf("DER wrong sequence tag accepted")
	}
	// Negative integer (missing 0x00 sign pad when MSB=1)
	negR := "30440220f1abb023518351cd71d881567b1ea663ed3efcf6c5132b354f28d3b0b7d383670220019f4113742a2b14bd25926b49c649155f267e60d3814b4c0cc84250e46f0083"
	if _, _, ok := ParseDERSignature(mustHex(t, negR)); ok {
		t.Fatalf("DER negative integer accepted")
	}
	// Unnecessary leading 0x00 padding when next byte MSB=0
	overPadS := "3046022100f1abb023518351cd71d881567b1ea663ed3efcf6c5132b354f28d3b0b7d38367022100019f4113742a2b14bd25926b49c649155f267e60d3814b4c0cc84250e46f0083"
	if _, _, ok := ParseDERSignature(mustHex(t, overPadS)); ok {
		t.Fatalf("DER unnecessary 0x00 padding accepted")
	}
	// Truncated
	if _, _, ok := ParseDERSignature(mustHex(t, "3006020101")); ok {
		t.Fatalf("truncated DER accepted")
	}
}

func TestCombTableEquivalenceAndLowS(t *testing.T) {
	qx := mustHex(t, "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6")
	qy := mustHex(t, "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299")
	r1 := mustHex(t, "EFD48B2AACB6A8FD1140DD9CD45E81D69D2C877B56AAF991C34D0EA84EAF3716")
	s1 := mustHex(t, "F7CB1C942D657C41D436C7A1B6E29F65F3E900DBB9AFF4064DC4AB2F843ACDA8")
	d1 := sha256.Sum256([]byte("sample"))

	r2 := mustHex(t, "F1ABB023518351CD71D881567B1EA663ED3EFCF6C5132B354F28D3B0B7D38367")
	s2 := mustHex(t, "019F4113742A2B14BD25926B49C649155F267E60D3814B4C0CC84250E46F0083")
	d2 := sha256.Sum256([]byte("test"))

	tbl, ok := BuildCombTable(qx, qy)
	if !ok || tbl == nil {
		t.Fatalf("BuildCombTable failed")
	}
	// Vector 1 (high-S)
	if !VerifyWithComb(tbl, d1[:], r1, s1) {
		t.Fatalf("VerifyWithComb failed on vector 1")
	}
	if VerifyLowSWithComb(tbl, d1[:], r1, s1) {
		t.Fatalf("VerifyLowSWithComb must reject high-S vector 1")
	}
	s1Low, okLow := NormalizeS(s1)
	if !okLow || !VerifyLowSWithComb(tbl, d1[:], r1, s1Low) {
		t.Fatalf("VerifyLowSWithComb failed on normalized vector 1")
	}
	// Vector 2 (low-S)
	if !VerifyLowSWithComb(tbl, d2[:], r2, s2) {
		t.Fatalf("VerifyLowSWithComb failed on vector 2")
	}
	// Nil and uninitialized zero-value CombTable rejected
	var nilTbl *CombTable
	if VerifyWithComb(nilTbl, d2[:], r2, s2) {
		t.Fatalf("nil CombTable accepted")
	}
	zeroTbl := &CombTable{}
	if VerifyWithComb(zeroTbl, d2[:], r2, s2) {
		t.Fatalf("uninitialized zero CombTable accepted")
	}
	// VerifyDERLowSWithComb accepts valid low-S DER and rejects high-S DER
	derLow := mustHex(t, "3045022100f1abb023518351cd71d881567b1ea663ed3efcf6c5132b354f28d3b0b7d383670220019f4113742a2b14bd25926b49c649155f267e60d3814b4c0cc84250e46f0083")
	if !VerifyDERLowSWithComb(tbl, d2[:], derLow) {
		t.Fatalf("VerifyDERLowSWithComb rejected valid low-S DER")
	}
	derHigh := mustHex(t, "3046022100efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716022100f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8")
	if VerifyDERLowSWithComb(tbl, d1[:], derHigh) {
		t.Fatalf("VerifyDERLowSWithComb accepted high-S DER")
	}
	// Tampered digest rejected
	bad := sha256.Sum256([]byte("wrong"))
	if VerifyWithComb(tbl, bad[:], r2, s2) {
		t.Fatalf("VerifyWithComb accepted tampered digest")
	}
}
