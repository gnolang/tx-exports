// Package webauthn implements W3C WebAuthn / FIDO2 assertion verification in pure Gno.
//
// It parses authenticatorData (rpIdHash, UP/UV biometric flags, monotonic signCount),
// strictly validates top-level clientDataJSON fields (type, base64url challenge binding,
// origin binding, crossOrigin == false rejection, duplicate-key rejection),
// computes SHA-256(authenticatorData || SHA-256(clientDataJSON)), and verifies
// hardware signatures over both COSE ES256 (NIST P-256 via p/lockr/v1/p256) and
// COSE EdDSA (Ed25519 via native crypto/ed25519).
package webauthn

import (
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"strings"

	"gno.land/p/g19uas8z74emcj524csnt8ldpnwu2nltfa67t97x/lockr/v1/p256"
)

const (
	// COSE cryptographic algorithm identifiers (RFC 8152 / WebAuthn)
	AlgES256 = -7 // ECDSA w/ SHA-256 over NIST P-256 (Apple TouchID, Windows Hello, Android)
	AlgEdDSA = -8 // Ed25519 (YubiKey 5, Chrome/Firefox/1Password)

	// AuthenticatorData flag bits (W3C WebAuthn Â§6.1)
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
	ExpectedRPID      string // e.g. "lockr.gno.land" or "localhost"
	ExpectedOrigin    string // e.g. "https://lockr.gno.land" or "http://localhost:5175"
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

type parsedClientData struct {
	typ            string
	hasType        bool
	challenge      string
	hasChallenge   bool
	origin         string
	hasOrigin      bool
	crossOrigin    bool
	hasCrossOrigin bool
}

// VerifyClientData strictly parses top-level clientDataJSON fields, rejects duplicate keys,
// rejects crossOrigin:true (W3C WebAuthn Â§7.2 iframe/clickjacking protection), and validates
// type == "webauthn.get", exact base64url challenge match, and exact origin match.
func VerifyClientData(clientDataJSON []byte, expectedChallenge []byte, expectedOrigin string) error {
	if len(expectedChallenge) == 0 {
		return errors.New("expectedChallenge must not be empty")
	}
	if expectedOrigin == "" {
		return errors.New("expectedOrigin must not be empty")
	}
	cd, err := parseClientDataObject(string(clientDataJSON))
	if err != nil {
		return err
	}

	if !cd.hasType || cd.typ != "webauthn.get" {
		return errors.New("clientDataJSON type must be webauthn.get")
	}

	wantChallenge := base64.RawURLEncoding.EncodeToString(expectedChallenge)
	if !cd.hasChallenge || cd.challenge != wantChallenge {
		return errors.New("clientDataJSON challenge mismatch")
	}

	if !cd.hasOrigin || cd.origin != expectedOrigin {
		return errors.New("clientDataJSON origin mismatch")
	}

	if cd.hasCrossOrigin && cd.crossOrigin {
		return errors.New("clientDataJSON crossOrigin assertions are forbidden")
	}
	return nil
}

// ComputeSigningDigest computes SHA-256(authenticatorData || SHA-256(clientDataJSON))
// as required by W3C WebAuthn Level 2/3 Â§7.2 step 19-20.
func ComputeSigningDigest(authenticatorData, clientDataJSON []byte) [32]byte {
	clientHash := sha256.Sum256(clientDataJSON)
	buf := make([]byte, len(authenticatorData)+32)
	copy(buf, authenticatorData)
	copy(buf[len(authenticatorData):], clientHash[:])
	return sha256.Sum256(buf)
}

// VerifyP256Assertion verifies a full WebAuthn ES256 (NIST P-256) assertion.
// Hardware authenticators (Apple Secure Enclave, Windows TPM, Android Keystore) may emit
// either high-S or low-S DER signatures; replay is prevented at the vault layer via account nonce.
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
	// Per WebAuthn Â§7.2 / RFC 8032, Ed25519 signs authenticatorData || SHA-256(clientDataJSON) directly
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
	if opts.ExpectedRPID == "" {
		return nil, errors.New("ExpectedRPID must not be empty")
	}
	authData, err := ParseAuthenticatorData(assertion.AuthenticatorData)
	if err != nil {
		return nil, err
	}
	// Enforce RP ID hash match (anti-phishing domain binding)
	wantRP := sha256.Sum256([]byte(opts.ExpectedRPID))
	if authData.RPIDHash != wantRP {
		return nil, errors.New("authenticatorData rpIdHash mismatch")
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

// --- Strict Top-Level JSON Object Scanner (RFC 8259 subset for clientDataJSON) ---

func skipWS(s string, i int) int {
	for i < len(s) && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r') {
		i++
	}
	return i
}

func parseJSONString(s string, i int) (string, int, error) {
	if i >= len(s) || s[i] != '"' {
		return "", i, errors.New("expected JSON string")
	}
	i++
	var b strings.Builder
	for i < len(s) {
		c := s[i]
		if c == '"' {
			return b.String(), i + 1, nil
		}
		if c < 0x20 {
			return "", i, errors.New("unescaped control character in JSON string")
		}
		if c == '\\' {
			i++
			if i >= len(s) {
				return "", i, errors.New("unterminated JSON escape")
			}
			switch s[i] {
			case '"', '\\', '/':
				b.WriteByte(s[i])
			case 'b':
				b.WriteByte('\b')
			case 'f':
				b.WriteByte('\f')
			case 'n':
				b.WriteByte('\n')
			case 'r':
				b.WriteByte('\r')
			case 't':
				b.WriteByte('\t')
			case 'u':
				// Reject \uXXXX escapes in WebAuthn clientDataJSON security fields to prevent
				// encoding ambiguity or surrogate-pair spoofing.
				if i+4 >= len(s) {
					return "", i, errors.New("truncated unicode escape")
				}
				return "", i, errors.New("unicode escapes not permitted in clientDataJSON")
			default:
				return "", i, errors.New("invalid JSON escape sequence")
			}
			i++
			continue
		}
		b.WriteByte(c)
		i++
	}
	return "", i, errors.New("unterminated JSON string")
}

func skipJSONValue(s string, i int, depth int) (int, error) {
	if depth > 8 {
		return i, errors.New("JSON nesting too deep")
	}
	i = skipWS(s, i)
	if i >= len(s) {
		return i, errors.New("unexpected end of JSON value")
	}
	switch s[i] {
	case '"':
		_, next, err := parseJSONString(s, i)
		return next, err
	case '{':
		i = skipWS(s, i+1)
		if i < len(s) && s[i] == '}' {
			return i + 1, nil
		}
		for {
			_, next, err := parseJSONString(s, i)
			if err != nil {
				return i, err
			}
			i = skipWS(s, next)
			if i >= len(s) || s[i] != ':' {
				return i, errors.New("expected ':' in nested object")
			}
			i, err = skipJSONValue(s, i+1, depth+1)
			if err != nil {
				return i, err
			}
			i = skipWS(s, i)
			if i >= len(s) {
				return i, errors.New("unterminated nested object")
			}
			if s[i] == '}' {
				return i + 1, nil
			}
			if s[i] != ',' {
				return i, errors.New("expected ',' or '}' in nested object")
			}
			i = skipWS(s, i+1)
		}
	case '[':
		i = skipWS(s, i+1)
		if i < len(s) && s[i] == ']' {
			return i + 1, nil
		}
		for {
			var err error
			i, err = skipJSONValue(s, i, depth+1)
			if err != nil {
				return i, err
			}
			i = skipWS(s, i)
			if i >= len(s) {
				return i, errors.New("unterminated array")
			}
			if s[i] == ']' {
				return i + 1, nil
			}
			if s[i] != ',' {
				return i, errors.New("expected ',' or ']' in array")
			}
			i = skipWS(s, i+1)
		}
	case 't':
		if i+4 <= len(s) && s[i:i+4] == "true" {
			return i + 4, nil
		}
		return i, errors.New("invalid literal")
	case 'f':
		if i+5 <= len(s) && s[i:i+5] == "false" {
			return i + 5, nil
		}
		return i, errors.New("invalid literal")
	case 'n':
		if i+4 <= len(s) && s[i:i+4] == "null" {
			return i + 4, nil
		}
		return i, errors.New("invalid literal")
	default:
		// Number
		start := i
		if s[i] == '-' {
			i++
		}
		digits := 0
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			i++
			digits++
		}
		if digits == 0 {
			return start, errors.New("invalid JSON value")
		}
		if i < len(s) && s[i] == '.' {
			i++
			frac := 0
			for i < len(s) && s[i] >= '0' && s[i] <= '9' {
				i++
				frac++
			}
			if frac == 0 {
				return i, errors.New("invalid JSON number")
			}
		}
		if i < len(s) && (s[i] == 'e' || s[i] == 'E') {
			i++
			if i < len(s) && (s[i] == '+' || s[i] == '-') {
				i++
			}
			exp := 0
			for i < len(s) && s[i] >= '0' && s[i] <= '9' {
				i++
				exp++
			}
			if exp == 0 {
				return i, errors.New("invalid JSON exponent")
			}
		}
		return i, nil
	}
}

func parseClientDataObject(s string) (*parsedClientData, error) {
	i := skipWS(s, 0)
	if i >= len(s) || s[i] != '{' {
		return nil, errors.New("malformed clientDataJSON envelope")
	}
	i = skipWS(s, i+1)
	if i >= len(s) || s[i] == '}' {
		return nil, errors.New("empty clientDataJSON")
	}

	out := &parsedClientData{}
	seen := make(map[string]bool)

	for {
		key, next, err := parseJSONString(s, i)
		if err != nil {
			return nil, errors.New("invalid clientDataJSON key: " + err.Error())
		}
		if seen[key] {
			return nil, errors.New("duplicate key in clientDataJSON: " + key)
		}
		seen[key] = true

		i = skipWS(s, next)
		if i >= len(s) || s[i] != ':' {
			return nil, errors.New("expected ':' after key in clientDataJSON")
		}
		i = skipWS(s, i+1)

		switch key {
		case "type":
			val, vnext, err := parseJSONString(s, i)
			if err != nil {
				return nil, errors.New("clientDataJSON type must be string")
			}
			out.typ = val
			out.hasType = true
			i = vnext
		case "challenge":
			val, vnext, err := parseJSONString(s, i)
			if err != nil {
				return nil, errors.New("clientDataJSON challenge must be string")
			}
			out.challenge = val
			out.hasChallenge = true
			i = vnext
		case "origin":
			val, vnext, err := parseJSONString(s, i)
			if err != nil {
				return nil, errors.New("clientDataJSON origin must be string")
			}
			out.origin = val
			out.hasOrigin = true
			i = vnext
		case "crossOrigin":
			if i+4 <= len(s) && s[i:i+4] == "true" {
				out.crossOrigin = true
				out.hasCrossOrigin = true
				i += 4
			} else if i+5 <= len(s) && s[i:i+5] == "false" {
				out.crossOrigin = false
				out.hasCrossOrigin = true
				i += 5
			} else {
				return nil, errors.New("clientDataJSON crossOrigin must be boolean")
			}
		default:
			vnext, err := skipJSONValue(s, i, 1)
			if err != nil {
				return nil, errors.New("invalid clientDataJSON field: " + err.Error())
			}
			i = vnext
		}

		i = skipWS(s, i)
		if i >= len(s) {
			return nil, errors.New("unterminated clientDataJSON object")
		}
		if s[i] == '}' {
			i = skipWS(s, i+1)
			if i != len(s) {
				return nil, errors.New("trailing garbage in clientDataJSON")
			}
			return out, nil
		}
		if s[i] != ',' {
			return nil, errors.New("expected ',' or '}' in clientDataJSON")
		}
		i = skipWS(s, i+1)
	}
}
