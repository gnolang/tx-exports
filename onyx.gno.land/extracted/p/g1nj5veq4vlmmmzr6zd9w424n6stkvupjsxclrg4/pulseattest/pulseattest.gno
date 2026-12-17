// Package pulseattest builds and verifies the LATIDO oracle attestation
// (protocol v1, see docs/PROTOCOL.md).
//
// It contains pure functions only: no state, no realm logic, no time and no
// randomness. The realm uses it to rebuild the exact message the oracle
// signed and to check the Ed25519 signature over it.
package pulseattest

import (
	"crypto/ed25519"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
)

const (
	// tag is the literal first field of every v1 message.
	tag       = "latido:v1"
	separator = "|"

	// Gno's crypto/ed25519 exposes only Verify, not the size constants.
	publicKeySize = 32
	signatureSize = 64
)

// Message returns the exact text the oracle signs:
//
//	latido:v1|<chainID>|<realmPath>|<challengeID>|<user>|<sessionHash>|<score>|<expires>
//
// score and expires are rendered as plain base-10 integers (no sign for
// valid values, no leading zeros, no decimals).
//
// Message does NOT validate its arguments. A field containing the separator
// would change the number of fields, so the caller must have validated each
// one against the syntax in docs/PROTOCOL.md section 4 (the realm validates
// challengeID, score and expires; the oracle validates the rest) before
// calling. A message built from unvalidated input simply fails Verify.
func Message(chainID, realmPath, challengeID, user, sessionHash string, score int, expires int64) string {
	return strings.Join([]string{
		tag,
		chainID,
		realmPath,
		challengeID,
		user,
		sessionHash,
		strconv.Itoa(score),
		strconv.FormatInt(expires, 10),
	}, separator)
}

// decodeSignature converts a signature from hex to bytes, accepting exactly
// 128 hex characters (64 bytes). Case follows encoding/hex, which accepts
// both; producers emit lowercase.
func decodeSignature(sigHex string) ([]byte, error) {
	if len(sigHex) != 2*signatureSize {
		return nil, errors.New("pulseattest: signature must be 128 hex characters")
	}
	sig, err := hex.DecodeString(sigHex)
	if err != nil {
		return nil, errors.New("pulseattest: signature is not valid hex")
	}
	return sig, nil
}

// Verify reports whether sigHex is a valid Ed25519 signature of msg under
// pubKey. msg is signed as its raw UTF-8 bytes (no hashing, no hex decoding).
//
// Verify returns false, and never panics, for any malformed input: a public
// key that is not 32 bytes, a signature that is not exactly 128 hex
// characters or contains non-hex characters, or empty inputs. Gno's
// ed25519.Verify additionally rejects small-order public keys.
func Verify(pubKey []byte, msg string, sigHex string) bool {
	if len(pubKey) != publicKeySize || len(msg) == 0 {
		return false
	}
	sig, err := decodeSignature(sigHex)
	if err != nil {
		return false
	}
	return ed25519.Verify(pubKey, []byte(msg), sig)
}
