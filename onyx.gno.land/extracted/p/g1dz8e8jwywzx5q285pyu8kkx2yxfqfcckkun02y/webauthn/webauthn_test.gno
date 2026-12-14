package webauthn

import (
	"encoding/hex"
	"strings"
	"testing"

	"gno.land/p/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/p256"
)

func mustHex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

func mustHash32(s string) [32]byte {
	b := mustHex(s)
	var out [32]byte
	copy(out[:], b)
	return out
}

var (
	waPubX           = mustHex("e5d0ac63dbeee4b4665bc94c937aa2ffeb27417a4e551ba038eb54792846311d")
	waPubY           = mustHex("e4cbeb463a0d6e05f97da3fda39cf4315ce6ca877cfd03a12243a0a356dc88ab")
	waRPIDHash       = mustHash32("a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df79")
	waOrigin         = "https://signet.gno.land"
	waChallenge      = mustHex("9d8f977cec86432b7dc88d0864ca2be34cd5178fd549dee01c964f3329735309")
	waAuthData       = mustHex("a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df791d0000002a")
	waClientDataJSON = `{"type":"webauthn.get","challenge":"nY-XfOyGQyt9yI0IZMor40zVF4_VSd7gHJZPMylzUwk","origin":"https://signet.gno.land","crossOrigin":false,"other_keys_can_be_added_here":"do not compare clientDataJSON against a template"}`
	waSigDerLow      = mustHex("3045022100b1e63135b4360af34caeeb0ba3ec3ed1d733478fefdfecb1c3a8af4366554af3022019736efd27d68109fdac2484eaa7cf297f9c2d24456cc09e9006a8e1b0c8b062")
	waSigDerHigh     = mustHex("3046022100b1e63135b4360af34caeeb0ba3ec3ed1d733478fefdfecb1c3a8af4366554af3022100e68c9101d8297ef70253db7b155830d63d4acd8961aadde663b321e14b9a74ef")
	waSigRawLow      = mustHex("b1e63135b4360af34caeeb0ba3ec3ed1d733478fefdfecb1c3a8af4366554af319736efd27d68109fdac2484eaa7cf297f9c2d24456cc09e9006a8e1b0c8b062")
)

func TestVerifyAssertionValidDERAndRaw(t *testing.T) {
	// 1. Stateless VerifyAssertion with ASN.1 DER low-S signature
	res, err := VerifyAssertion(waPubX, waPubY, waRPIDHash, waOrigin, waChallenge, true, waAuthData, waClientDataJSON, waSigDerLow)
	if err != nil {
		t.Fatalf("VerifyAssertion valid DER failed: %v", err)
	}
	if !res.AuthData.UP || !res.AuthData.UV || !res.AuthData.BE || !res.AuthData.BS {
		t.Fatalf("unexpected authData flags: %+v", res.AuthData)
	}
	if res.AuthData.SignCount != 42 {
		t.Fatalf("expected signCount 42, got %d", res.AuthData.SignCount)
	}
	if res.ClientData.Origin != waOrigin {
		t.Fatalf("origin mismatch: %s", res.ClientData.Origin)
	}

	// 2. Fast CombTable VerifyAssertionComb with DER and raw 64-byte signatures
	tbl, err := p256.PrecomputeComb(waPubX, waPubY)
	if err != nil {
		t.Fatalf("PrecomputeComb failed: %v", err)
	}
	if _, err := VerifyAssertionComb(tbl, waRPIDHash, waOrigin, waChallenge, true, waAuthData, waClientDataJSON, waSigDerLow); err != nil {
		t.Fatalf("VerifyAssertionComb DER failed: %v", err)
	}
	if _, err := VerifyAssertionComb(tbl, waRPIDHash, waOrigin, waChallenge, true, waAuthData, waClientDataJSON, waSigRawLow); err != nil {
		t.Fatalf("VerifyAssertionComb raw 64-byte failed: %v", err)
	}
}

func TestWebAuthnAdversarialTampering(t *testing.T) {
	tbl, err := p256.PrecomputeComb(waPubX, waPubY)
	if err != nil {
		t.Fatalf("PrecomputeComb failed: %v", err)
	}

	// 1. Phishing: wrong rpIdHash
	badRP := waRPIDHash
	badRP[0] ^= 0xff
	if _, err := VerifyAssertionComb(tbl, badRP, waOrigin, waChallenge, true, waAuthData, waClientDataJSON, waSigDerLow); err == nil {
		t.Fatalf("phished rpIdHash must fail")
	}

	// 2. Phishing: wrong origin
	if _, err := VerifyAssertionComb(tbl, waRPIDHash, "https://evil.signet.gno.land", waChallenge, true, waAuthData, waClientDataJSON, waSigDerLow); err == nil {
		t.Fatalf("wrong origin must fail")
	}

	// 3. Challenge mismatch (relayer tampered payload!)
	badChal := append([]byte(nil), waChallenge...)
	badChal[31] ^= 0x01
	if _, err := VerifyAssertionComb(tbl, waRPIDHash, waOrigin, badChal, true, waAuthData, waClientDataJSON, waSigDerLow); err == nil {
		t.Fatalf("challenge mismatch must fail")
	}

	// 4. High-S signature malleability rejected
	if _, err := VerifyAssertionComb(tbl, waRPIDHash, waOrigin, waChallenge, true, waAuthData, waClientDataJSON, waSigDerHigh); err == nil {
		t.Fatalf("high-S malleated signature must fail")
	}

	// 5. Tampered signCount breaks cryptographic signature
	badAD := append([]byte(nil), waAuthData...)
	badAD[36] = 43
	if _, err := VerifyAssertionComb(tbl, waRPIDHash, waOrigin, waChallenge, true, badAD, waClientDataJSON, waSigDerLow); err == nil {
		t.Fatalf("tampered signCount must fail signature verification")
	}

	// 6. Missing UP or UV flags rejected
	noUP := append([]byte(nil), waAuthData...)
	noUP[32] &^= flagUP
	if _, err := VerifyAssertionComb(tbl, waRPIDHash, waOrigin, waChallenge, false, noUP, waClientDataJSON, waSigDerLow); err == nil {
		t.Fatalf("missing UP flag must fail")
	}
	noUV := append([]byte(nil), waAuthData...)
	noUV[32] &^= flagUV
	if _, err := VerifyAssertionComb(tbl, waRPIDHash, waOrigin, waChallenge, true, noUV, waClientDataJSON, waSigDerLow); err == nil {
		t.Fatalf("missing UV flag when requireUV=true must fail")
	}

	// 7. Wrong clientData.type ("webauthn.create") rejected
	createCD := strings.Replace(waClientDataJSON, "webauthn.get", "webauthn.create", 1)
	if _, err := VerifyAssertionComb(tbl, waRPIDHash, waOrigin, waChallenge, true, waAuthData, createCD, waSigDerLow); err == nil {
		t.Fatalf("webauthn.create type must fail")
	}

	// 8. crossOrigin: true rejected
	crossCD := strings.Replace(waClientDataJSON, `"crossOrigin":false`, `"crossOrigin":true`, 1)
	if _, err := VerifyAssertionComb(tbl, waRPIDHash, waOrigin, waChallenge, true, waAuthData, crossCD, waSigDerLow); err == nil {
		t.Fatalf("crossOrigin=true must fail")
	}
}

func TestStrictClientDataAndDERParsers(t *testing.T) {
	// Duplicate JSON key smuggling must fail
	dupJSON := `{"type":"webauthn.get","challenge":"abc","challenge":"def","origin":"https://signet.gno.land"}`
	if _, err := ParseClientData(dupJSON); err == nil {
		t.Fatalf("duplicate challenge key must be rejected")
	}
	// Trailing garbage must fail
	trailingJSON := waClientDataJSON + ` extra`
	if _, err := ParseClientData(trailingJSON); err == nil {
		t.Fatalf("trailing garbage after JSON object must be rejected")
	}
	// Non-object JSON must fail
	if _, err := ParseClientData(`["webauthn.get"]`); err == nil {
		t.Fatalf("JSON array must be rejected")
	}

	// Strict ASN.1 DER rejections:
	// (a) Trailing byte after valid DER
	derTrail := append(append([]byte(nil), waSigDerLow...), 0x00)
	if _, _, err := ParseDERSignature(derTrail); err == nil {
		t.Fatalf("DER with trailing byte must fail")
	}
	// (b) Negative integer (MSB 0x80 without leading 0x00)
	negDER := []byte{0x30, 0x06, 0x02, 0x01, 0x80, 0x02, 0x01, 0x01}
	if _, _, err := ParseDERSignature(negDER); err == nil {
		t.Fatalf("negative DER integer must fail")
	}
	// (c) Non-minimal leading zero (0x00 followed by 0x01 which has MSB=0)
	nonMinDER := []byte{0x30, 0x07, 0x02, 0x02, 0x00, 0x01, 0x02, 0x01, 0x01}
	if _, _, err := ParseDERSignature(nonMinDER); err == nil {
		t.Fatalf("non-minimal leading zero in DER integer must fail")
	}
	// (d) Short authData (< 37 bytes)
	if _, err := ParseAuthData(waAuthData[:36]); err == nil {
		t.Fatalf("36-byte authData must fail")
	}
}
