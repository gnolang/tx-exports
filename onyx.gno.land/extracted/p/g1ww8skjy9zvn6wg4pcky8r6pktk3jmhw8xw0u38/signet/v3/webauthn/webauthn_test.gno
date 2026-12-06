package webauthn

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"testing"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/signet/v3/p256"
)

func buildAuthData(rpID string, flags byte, signCount uint32) []byte {
	rpHash := sha256.Sum256([]byte(rpID))
	out := make([]byte, 37)
	copy(out[:32], rpHash[:])
	out[32] = flags
	binary.BigEndian.PutUint32(out[33:37], signCount)
	return out
}

func buildClientData(typ, origin string, challenge []byte) []byte {
	ch := base64.RawURLEncoding.EncodeToString(challenge)
	return []byte(`{"type":"` + typ + `","challenge":"` + ch + `","origin":"` + origin + `","crossOrigin":false}`)
}

func TestParseAuthenticatorDataAndSignCount(t *testing.T) {
	raw := buildAuthData("signet.gno.land", FlagUserPresent|FlagUserVerified, 42)
	parsed, err := ParseAuthenticatorData(raw)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if parsed.SignCount != 42 {
		t.Fatalf("expected signCount=42, got %d", parsed.SignCount)
	}
	if parsed.Flags&(FlagUserPresent|FlagUserVerified) != (FlagUserPresent | FlagUserVerified) {
		t.Fatalf("flags mismatch")
	}
	if _, err := ParseAuthenticatorData(raw[:36]); err == nil {
		t.Fatalf("expected error for truncated authenticatorData")
	}
}

func TestVerifyClientDataValidAndWithNestedTokenBinding(t *testing.T) {
	ch := sha256.Sum256([]byte("tx-intent-nonce-1"))
	chB64 := base64.RawURLEncoding.EncodeToString(ch[:])
	good := []byte(`{"type":"webauthn.get","challenge":"` + chB64 + `","origin":"https://signet.gno.land","crossOrigin":false,"tokenBinding":{"status":"present","id":"abc"}}`)
	if err := VerifyClientData(good, ch[:], "https://signet.gno.land"); err != nil {
		t.Fatalf("valid clientDataJSON with tokenBinding rejected: %v", err)
	}
}

func TestVerifyClientDataRejectsCrossOriginTrue(t *testing.T) {
	ch := sha256.Sum256([]byte("tx-intent-nonce-1"))
	chB64 := base64.RawURLEncoding.EncodeToString(ch[:])
	iframeAttack := []byte(`{"type":"webauthn.get","challenge":"` + chB64 + `","origin":"https://signet.gno.land","crossOrigin":true}`)
	if err := VerifyClientData(iframeAttack, ch[:], "https://signet.gno.land"); err == nil {
		t.Fatalf("crossOrigin:true assertion was accepted (iframe clickjacking vulnerability)")
	}
}

func TestVerifyClientDataRejectsDuplicateAndNestedKeySpoofing(t *testing.T) {
	ch := sha256.Sum256([]byte("tx-intent-nonce-1"))
	chB64 := base64.RawURLEncoding.EncodeToString(ch[:])

	// Duplicate top-level key
	dupKey := []byte(`{"type":"webauthn.create","type":"webauthn.get","challenge":"` + chB64 + `","origin":"https://signet.gno.land","crossOrigin":false}`)
	if err := VerifyClientData(dupKey, ch[:], "https://signet.gno.land"); err == nil {
		t.Fatalf("duplicate key in clientDataJSON accepted")
	}

	// Nested object key spoofing origin before real top-level origin
	nestedSpoof := []byte(`{"extra":{"origin":"https://signet.gno.land"},"type":"webauthn.get","challenge":"` + chB64 + `","origin":"https://evil.com","crossOrigin":false}`)
	if err := VerifyClientData(nestedSpoof, ch[:], "https://signet.gno.land"); err == nil {
		t.Fatalf("nested object origin spoofing accepted")
	}

	// Trailing garbage
	trailing := []byte(`{"type":"webauthn.get","challenge":"` + chB64 + `","origin":"https://signet.gno.land","crossOrigin":false}GARBAGE`)
	if err := VerifyClientData(trailing, ch[:], "https://signet.gno.land"); err == nil {
		t.Fatalf("trailing garbage accepted")
	}

	// Unicode escape smuggling
	unicodeEsc := []byte(`{"type":"webauthn.\u0067et","challenge":"` + chB64 + `","origin":"https://signet.gno.land","crossOrigin":false}`)
	if err := VerifyClientData(unicodeEsc, ch[:], "https://signet.gno.land"); err == nil {
		t.Fatalf("unicode escape accepted")
	}
}

func TestVerifyClientDataAdversarialFields(t *testing.T) {
	ch := sha256.Sum256([]byte("tx-intent-nonce-1"))
	good := buildClientData("webauthn.get", "https://signet.gno.land", ch[:])

	badType := buildClientData("webauthn.create", "https://signet.gno.land", ch[:])
	if err := VerifyClientData(badType, ch[:], "https://signet.gno.land"); err == nil {
		t.Fatalf("wrong type accepted")
	}
	otherCh := sha256.Sum256([]byte("tx-intent-nonce-2"))
	if err := VerifyClientData(good, otherCh[:], "https://signet.gno.land"); err == nil {
		t.Fatalf("wrong challenge accepted")
	}
	if err := VerifyClientData(good, ch[:], "https://evil-phish.example"); err == nil {
		t.Fatalf("wrong origin accepted")
	}
	// Fail-closed: empty origin or empty challenge rejected
	if err := VerifyClientData(good, ch[:], ""); err == nil {
		t.Fatalf("empty expectedOrigin accepted")
	}
	if err := VerifyClientData(good, nil, "https://signet.gno.land"); err == nil {
		t.Fatalf("empty expectedChallenge accepted")
	}
}

func TestCheckAssertionBindingsRejectsPhishingAndMissingFlags(t *testing.T) {
	ch := sha256.Sum256([]byte("nonce-7"))
	opts := VerifyOptions{
		ExpectedRPID:      "signet.gno.land",
		ExpectedOrigin:    "https://signet.gno.land",
		ExpectedChallenge: ch[:],
		RequireUV:         true,
	}

	good := Assertion{
		AuthenticatorData: buildAuthData("signet.gno.land", FlagUserPresent|FlagUserVerified, 1),
		ClientDataJSON:    buildClientData("webauthn.get", "https://signet.gno.land", ch[:]),
	}
	if _, err := checkAssertionBindings(good, opts); err != nil {
		t.Fatalf("valid bindings rejected: %v", err)
	}

	badRP := good
	badRP.AuthenticatorData = buildAuthData("evil.com", FlagUserPresent|FlagUserVerified, 1)
	if _, err := checkAssertionBindings(badRP, opts); err == nil {
		t.Fatalf("phishing RP ID accepted")
	}

	noUP := good
	noUP.AuthenticatorData = buildAuthData("signet.gno.land", FlagUserVerified, 1)
	if _, err := checkAssertionBindings(noUP, opts); err == nil {
		t.Fatalf("missing UP flag accepted")
	}

	noUV := good
	noUV.AuthenticatorData = buildAuthData("signet.gno.land", FlagUserPresent, 1)
	if _, err := checkAssertionBindings(noUV, opts); err == nil {
		t.Fatalf("missing UV flag accepted when RequireUV=true")
	}

	// Fail-closed: empty ExpectedRPID rejected
	emptyRP := opts
	emptyRP.ExpectedRPID = ""
	if _, err := checkAssertionBindings(good, emptyRP); err == nil {
		t.Fatalf("empty ExpectedRPID accepted")
	}
}

func TestComputeSigningDigestDeterministic(t *testing.T) {
	ad := buildAuthData("localhost", FlagUserPresent, 0)
	cd := buildClientData("webauthn.get", "http://localhost:5175", []byte("abc"))
	d1 := ComputeSigningDigest(ad, cd)
	d2 := ComputeSigningDigest(ad, cd)
	if d1 != d2 {
		t.Fatalf("signing digest not deterministic")
	}
}

func mustHex(t *testing.T, s string) []byte {
	t.Helper()
	b, err := hex.DecodeString(s)
	if err != nil {
		t.Fatalf("bad hex: %v", err)
	}
	return b
}

func TestFullWebAuthnES256AndEd25519Assertions(t *testing.T) {
	ch := mustHex(t, "f8ef87c79d4ed619b26c1ed306a7b713983d81714389cdba3a91c570fc1b0189")
	ad := mustHex(t, "a1cf22a49174256e817e4674a3f524bef3dfbb8342a1ea588d40ba370673df790500000007")
	cd := []byte(`{"type":"webauthn.get","challenge":"-O-Hx51O1hmybB7TBqe3E5g9gXFDic26OpHFcPwbAYk","origin":"https://signet.gno.land","crossOrigin":false}`)
	opts := VerifyOptions{
		ExpectedRPID:      "signet.gno.land",
		ExpectedOrigin:    "https://signet.gno.land",
		ExpectedChallenge: ch,
		RequireUV:         true,
	}

	// 1. Real ES256 (NIST P-256) WebAuthn Assertion via CombTable AND stateless fallback
	pk, ok := p256.ParseUncompressedPubKey(mustHex(t, "0455d27d9210f7d42f9d2dbda2556abd1b5e7581964f232258e5b097432dce27405e2bfaa8234dcff6be48466c09417a1049f012b9ccdad489c5ea84b7e6e383ee"))
	if !ok {
		t.Fatalf("failed to parse P-256 pubkey")
	}
	comb, ok := p256.BuildCombTable(pk.X, pk.Y)
	if !ok {
		t.Fatalf("failed to build CombTable")
	}
	ecSig := mustHex(t, "304402200bfb083275f0427eee5914c9ef9e96ff932d7a57e15b9c3f6e100bf5cdad6e48022009d8dc030381f31b607fff707475ad8b6fde7cbd3874042197244aac8c834a63")
	parsed, err := VerifyP256Assertion(pk.X, pk.Y, comb, Assertion{
		AuthenticatorData: ad,
		ClientDataJSON:    cd,
		Signature:         ecSig,
	}, opts)
	if err != nil || parsed.SignCount != 7 {
		t.Fatalf("ES256 WebAuthn assertion (Comb) failed: %v", err)
	}
	if _, err := VerifyP256Assertion(pk.X, pk.Y, nil, Assertion{
		AuthenticatorData: ad,
		ClientDataJSON:    cd,
		Signature:         ecSig,
	}, opts); err != nil {
		t.Fatalf("ES256 WebAuthn assertion (stateless) failed: %v", err)
	}

	// Tampered ES256 signature must fail
	badEC := append([]byte(nil), ecSig...)
	badEC[len(badEC)-1] ^= 0x01
	if _, err := VerifyP256Assertion(pk.X, pk.Y, comb, Assertion{
		AuthenticatorData: ad,
		ClientDataJSON:    cd,
		Signature:         badEC,
	}, opts); err == nil {
		t.Fatalf("tampered ES256 signature accepted")
	}

	// 2. Real EdDSA (Ed25519) WebAuthn Assertion via native crypto/ed25519
	edPub := mustHex(t, "dff73b9cbed9bfe88c3703b89f84a851a04c5b0220b60dd7b7b7eadc014314b4")
	edSig := mustHex(t, "38262158a97b13161e1a574965b7dccf645b17c7b953e30128a4f24ef041e2962f8cbe716cce838fe543dcb03f3711bce1d423422e95c7064bdc2e6a3353900b")
	parsedEd, err := VerifyEd25519Assertion(edPub, Assertion{
		AuthenticatorData: ad,
		ClientDataJSON:    cd,
		Signature:         edSig,
	}, opts)
	if err != nil || parsedEd.SignCount != 7 {
		t.Fatalf("Ed25519 WebAuthn assertion failed: %v", err)
	}

	// Wrong key/sig length & tampered sig
	if _, err := VerifyEd25519Assertion(edPub[:31], Assertion{AuthenticatorData: ad, ClientDataJSON: cd, Signature: edSig}, opts); err == nil {
		t.Fatalf("short Ed25519 pubkey accepted")
	}
	if _, err := VerifyEd25519Assertion(edPub, Assertion{AuthenticatorData: ad, ClientDataJSON: cd, Signature: edSig[:63]}, opts); err == nil {
		t.Fatalf("short Ed25519 sig accepted")
	}
	badSig := append([]byte(nil), edSig...)
	badSig[0] ^= 0xff
	if _, err := VerifyEd25519Assertion(edPub, Assertion{
		AuthenticatorData: ad,
		ClientDataJSON:    cd,
		Signature:         badSig,
	}, opts); err == nil {
		t.Fatalf("tampered Ed25519 signature accepted")
	}
}
