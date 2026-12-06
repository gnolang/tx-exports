package webauthn

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"testing"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/signet/p256"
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

func TestVerifyClientDataValidAndAdversarial(t *testing.T) {
	ch := sha256.Sum256([]byte("tx-intent-nonce-1"))
	good := buildClientData("webauthn.get", "https://signet.gno.land", ch[:])
	if err := VerifyClientData(good, ch[:], "https://signet.gno.land"); err != nil {
		t.Fatalf("valid clientDataJSON rejected: %v", err)
	}

	// Wrong type (registration instead of assertion)
	badType := buildClientData("webauthn.create", "https://signet.gno.land", ch[:])
	if err := VerifyClientData(badType, ch[:], "https://signet.gno.land"); err == nil {
		t.Fatalf("wrong type accepted")
	}

	// Wrong challenge (replay/tamper)
	otherCh := sha256.Sum256([]byte("tx-intent-nonce-2"))
	if err := VerifyClientData(good, otherCh[:], "https://signet.gno.land"); err == nil {
		t.Fatalf("wrong challenge accepted")
	}

	// Wrong origin (phishing domain)
	if err := VerifyClientData(good, ch[:], "https://evil-phish.example"); err == nil {
		t.Fatalf("wrong origin accepted")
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

	// Valid bindings
	good := Assertion{
		AuthenticatorData: buildAuthData("signet.gno.land", FlagUserPresent|FlagUserVerified, 1),
		ClientDataJSON:    buildClientData("webauthn.get", "https://signet.gno.land", ch[:]),
	}
	if _, err := checkAssertionBindings(good, opts); err != nil {
		t.Fatalf("valid bindings rejected: %v", err)
	}

	// Phishing RP ID
	badRP := good
	badRP.AuthenticatorData = buildAuthData("evil.com", FlagUserPresent|FlagUserVerified, 1)
	if _, err := checkAssertionBindings(badRP, opts); err == nil {
		t.Fatalf("phishing RP ID accepted")
	}

	// Missing UP flag
	noUP := good
	noUP.AuthenticatorData = buildAuthData("signet.gno.land", FlagUserVerified, 1)
	if _, err := checkAssertionBindings(noUP, opts); err == nil {
		t.Fatalf("missing UP flag accepted")
	}

	// Missing UV flag when RequireUV=true
	noUV := good
	noUV.AuthenticatorData = buildAuthData("signet.gno.land", FlagUserPresent, 1)
	if _, err := checkAssertionBindings(noUV, opts); err == nil {
		t.Fatalf("missing UV flag accepted when RequireUV=true")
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

	// 1. Real ES256 (NIST P-256) WebAuthn Assertion via CombTable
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
		t.Fatalf("ES256 WebAuthn assertion failed: %v", err)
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

	// Tampered signature must fail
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
