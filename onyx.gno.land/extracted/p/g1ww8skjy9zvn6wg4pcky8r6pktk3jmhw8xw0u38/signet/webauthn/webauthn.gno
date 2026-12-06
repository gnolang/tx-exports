// Package webauthn implements W3C WebAuthn / FIDO2 assertion verification in pure Gno.
//
// It parses authenticatorData (rpIdHash, UP/UV biometric flags, monotonic signCount),
// verifies clientDataJSON (type, base64url challenge binding, origin binding),
// computes SHA-256(authenticatorData || SHA-256(clientDataJSON)), and verifies
// hardware signatures over both COSE ES256 (NIST P-256 via p/signet/p256) and
// COSE EdDSA (Ed25519 via native crypto/ed25519).
package webauthn

import (
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"strings"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/signet/p256"
)

const (
	// COSE cryptographic algorithm identifiers (RFC 8152 / WebAuthn)
	AlgES256 = -7 // ECDSA w/ SHA-256 over NIST P-256 (Apple TouchID, Windows Hello, Android)
	AlgEdDSA = -8 // Ed25519 (YubiKey 5, Chrome/Firefox/1Password)

	// AuthenticatorData flag bits (W3C WebAuthn §6.1)
	FlagUserPresent  byte = 0x01 // UP: user tapped authenticator
	FlagUserVerified byte = 0x04 // UV: biometric / PIN verified on hardware
)

// Assertion holds the raw fields returned by navigator.credentials.get().
type Assertion struct {
	AuthenticatorData []byte
	ClientDataJSON    []byte
	Signature         []byte // ASN.1 DER for ES256, or 64-byte raw sig for EdDSA
}

// ParsedAuthData holds the verified fields extracted from AuthenticatorData.
type ParsedAuthData struct {
	RPIDHash  [32]byte
	Flags     byte
	SignCount uint32
}

// VerifyOptions specifies the expected security bindings for a WebAuthn assertion.
type VerifyOptions struct {
	ExpectedRPID      string // e.g. "signet.gno.land" or "localhost"
	ExpectedOrigin    string // e.g. "https://signet.gno.land" or "http://localhost:5175"
	ExpectedChallenge []byte // Raw 32-byte tx intent challenge (encoded as base64url in clientDataJSON)
	RequireUV         bool   // Require hardware biometric/PIN User Verified flag
}

// ParseAuthenticatorData extracts rpIdHash, flags, and signCount from raw authenticatorData.
func ParseAuthenticatorData(raw []byte) (*ParsedAuthData, error) {
	if len(raw) < 37 {
		return nil, errors.New("authenticatorData too short (min 37 bytes)")
	}
	var out ParsedAuthData
	copy(out.RPIDHash[:], raw[:32])
	out.Flags = raw[32]
	out.SignCount = binary.BigEndian.Uint32(raw[33:37])
	return &out, nil
}

// VerifyClientData validates type == "webauthn.get", exact base64url challenge match,
// and exact origin match inside clientDataJSON without pulling in heavy reflection JSON.
func VerifyClientData(clientDataJSON []byte, expectedChallenge []byte, expectedOrigin string) error {
	s := string(clientDataJSON)
	if len(s) < 20 || s[0] != '{' || s[len(s)-1] != '}' {
		return errors.New("malformed clientDataJSON envelope")
	}

	// 1. Verify "type":"webauthn.get"
	typ, ok := extractJSONStringField(s, "type")
	if !ok || typ != "webauthn.get" {
		return errors.New("clientDataJSON type must be webauthn.get")
	}

	// 2. Verify "challenge":"<base64url-nopad(expectedChallenge)>"
	wantChallenge := base64.RawURLEncoding.EncodeToString(expectedChallenge)
	gotChallenge, ok := extractJSONStringField(s, "challenge")
	if !ok || gotChallenge != wantChallenge {
		return errors.New("clientDataJSON challenge mismatch")
	}

	// 3. Verify "origin" if specified
	if expectedOrigin != "" {
		gotOrigin, ok := extractJSONStringField(s, "origin")
		if !ok || gotOrigin != expectedOrigin {
			return errors.New("clientDataJSON origin mismatch")
		}
	}
	return nil
}

// ComputeSigningDigest computes SHA-256(authenticatorData || SHA-256(clientDataJSON))
// as required by W3C WebAuthn Level 2/3 §7.2 step 19-20.
func ComputeSigningDigest(authenticatorData, clientDataJSON []byte) [32]byte {
	clientHash := sha256.Sum256(clientDataJSON)
	buf := make([]byte, len(authenticatorData)+32)
	copy(buf, authenticatorData)
	copy(buf[len(authenticatorData):], clientHash[:])
	return sha256.Sum256(buf)
}

// VerifyP256Assertion verifies a full WebAuthn ES256 (NIST P-256) assertion.
// If comb != nil, uses the fast 64-doubling CombTable; otherwise falls back to stateless p256.VerifyDER.
func VerifyP256Assertion(
	qx, qy []byte,
	comb *p256.CombTable,
	assertion Assertion,
	opts VerifyOptions,
) (*ParsedAuthData, error) {
	authData, err := checkAssertionBindings(assertion, opts)
	if err != nil {
		return nil, err
	}
	digest := ComputeSigningDigest(assertion.AuthenticatorData, assertion.ClientDataJSON)
	var valid bool
	if comb != nil {
		valid = p256.VerifyDERWithComb(comb, digest[:], assertion.Signature)
	} else {
		valid = p256.VerifyDER(qx, qy, digest[:], assertion.Signature)
	}
	if !valid {
		return nil, errors.New("invalid ES256 (P-256) hardware signature")
	}
	return authData, nil
}

// VerifyEd25519Assertion verifies a full WebAuthn EdDSA (Ed25519) assertion using native crypto/ed25519.
func VerifyEd25519Assertion(
	pubKey []byte,
	assertion Assertion,
	opts VerifyOptions,
) (*ParsedAuthData, error) {
	if len(pubKey) != 32 {
		return nil, errors.New("invalid Ed25519 public key length")
	}
	if len(assertion.Signature) != 64 {
		return nil, errors.New("invalid Ed25519 signature length")
	}
	authData, err := checkAssertionBindings(assertion, opts)
	if err != nil {
		return nil, err
	}
	// Per WebAuthn §7.2 / RFC 8032, Ed25519 signs authenticatorData || SHA-256(clientDataJSON) directly
	clientHash := sha256.Sum256(assertion.ClientDataJSON)
	msg := make([]byte, len(assertion.AuthenticatorData)+32)
	copy(msg, assertion.AuthenticatorData)
	copy(msg[len(assertion.AuthenticatorData):], clientHash[:])

	if !ed25519.Verify(pubKey, msg, assertion.Signature) {
		return nil, errors.New("invalid Ed25519 WebAuthn signature")
	}
	return authData, nil
}

func checkAssertionBindings(assertion Assertion, opts VerifyOptions) (*ParsedAuthData, error) {
	authData, err := ParseAuthenticatorData(assertion.AuthenticatorData)
	if err != nil {
		return nil, err
	}
	// Enforce RP ID hash match (anti-phishing domain binding)
	if opts.ExpectedRPID != "" {
		wantRP := sha256.Sum256([]byte(opts.ExpectedRPID))
		if authData.RPIDHash != wantRP {
			return nil, errors.New("authenticatorData rpIdHash mismatch")
		}
	}
	// Enforce User Present (UP) flag
	if authData.Flags&FlagUserPresent == 0 {
		return nil, errors.New("authenticatorData missing User Present (UP) flag")
	}
	// Enforce User Verified (UV) biometric/PIN flag if requested
	if opts.RequireUV && authData.Flags&FlagUserVerified == 0 {
		return nil, errors.New("authenticatorData missing User Verified (UV) flag")
	}
	// Verify clientDataJSON bindings
	if err := VerifyClientData(assertion.ClientDataJSON, opts.ExpectedChallenge, opts.ExpectedOrigin); err != nil {
		return nil, err
	}
	return authData, nil
}

// extractJSONStringField extracts the value of a top-level JSON string field `"key":"value"`.
func extractJSONStringField(jsonStr, key string) (string, bool) {
	needle := `"` + key + `":`
	idx := strings.Index(jsonStr, needle)
	if idx < 0 {
		return "", false
	}
	rest := strings.TrimSpace(jsonStr[idx+len(needle):])
	if len(rest) == 0 || rest[0] != '"' {
		return "", false
	}
	rest = rest[1:]
	var b strings.Builder
	for i := 0; i < len(rest); i++ {
		c := rest[i]
		if c == '\\' {
			if i+1 >= len(rest) {
				return "", false
			}
			i++
			b.WriteByte(rest[i])
			continue
		}
		if c == '"' {
			return b.String(), true
		}
		b.WriteByte(c)
	}
	return "", false
}
