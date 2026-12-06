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

func TestWycheproofAdversarialRejections(t *testing.T) {
	qx := mustHex(t, "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6")
	qy := mustHex(t, "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299")
	r := mustHex(t, "F1ABB023518351CD71D881567B1EA663ED3EFCF6C5132B354F28D3B0B7D38367")
	s := mustHex(t, "019F4113742A2B14BD25926B49C649155F267E60D3814B4C0CC84250E46F0083")
	digest := sha256.Sum256([]byte("test"))
	zero := make([]byte, 32)

	badDigest := sha256.Sum256([]byte("tampered"))
	if Verify(qx, qy, badDigest[:], r, s) {
		t.Fatalf("accepted tampered digest")
	}
	if Verify(qx, qy, digest[:], zero, s) || Verify(qx, qy, digest[:], r, zero) {
		t.Fatalf("accepted zero r or s")
	}
	if Verify(qx, qy, digest[:], nBytes, s) {
		t.Fatalf("accepted r = N")
	}
	badQy := append([]byte(nil), qy...)
	badQy[31] ^= 0x01
	if Verify(qx, badQy, digest[:], r, s) {
		t.Fatalf("accepted off-curve public key")
	}
	if IsOnCurveBytes(zero, zero) {
		t.Fatalf("point at infinity accepted")
	}
}

func TestParseDERAndVerifyDER(t *testing.T) {
	qx := mustHex(t, "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6")
	qy := mustHex(t, "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299")
	digest := sha256.Sum256([]byte("test"))
	derHex := "3045" +
		"022100f1abb023518351cd71d881567b1ea663ed3efcf6c5132b354f28d3b0b7d38367" +
		"0220019f4113742a2b14bd25926b49c649155f267e60d3814b4c0cc84250e46f0083"

	if !VerifyDER(qx, qy, digest[:], mustHex(t, derHex)) {
		t.Fatalf("VerifyDER failed on valid WebAuthn DER signature")
	}
	if _, _, ok := ParseDERSignature(mustHex(t, derHex+"00")); ok {
		t.Fatalf("DER trailing byte accepted")
	}
	pubHex := "0460FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB67903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299"
	pk, ok := ParseUncompressedPubKey(mustHex(t, pubHex))
	if !ok || pk == nil {
		t.Fatalf("valid SEC1 pubkey rejected")
	}
}

func TestCombTableFastVerify(t *testing.T) {
	qx := mustHex(t, "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6")
	qy := mustHex(t, "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299")
	r := mustHex(t, "F1ABB023518351CD71D881567B1EA663ED3EFCF6C5132B354F28D3B0B7D38367")
	s := mustHex(t, "019F4113742A2B14BD25926B49C649155F267E60D3814B4C0CC84250E46F0083")
	digest := sha256.Sum256([]byte("test"))

	tbl, ok := BuildCombTable(qx, qy)
	if !ok || tbl == nil {
		t.Fatalf("BuildCombTable failed")
	}
	if !VerifyLowSWithComb(tbl, digest[:], r, s) {
		t.Fatalf("VerifyLowSWithComb failed on official RFC 6979 vector")
	}
	// Verify tampered digest fails
	bad := sha256.Sum256([]byte("wrong"))
	if VerifyWithComb(tbl, bad[:], r, s) {
		t.Fatalf("VerifyWithComb accepted tampered digest")
	}
}
