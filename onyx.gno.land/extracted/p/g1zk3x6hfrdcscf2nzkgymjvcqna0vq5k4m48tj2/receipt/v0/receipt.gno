package receipt

import (
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strings"
)

var (
	ErrBadKey       = errors.New("receipt: public key must be 32 bytes")
	ErrBadSignature = errors.New("receipt: signature must be 64 bytes of hex")
	ErrForged       = errors.New("receipt: signature does not match the signed text")
	ErrNoRequest    = errors.New("receipt: signed text does not name this request")
	ErrNoResponse   = errors.New("receipt: signed text does not name this response")
)

func HashHex(body string) string {
	sum := sha256.Sum256([]byte(body))
	return hex.EncodeToString(sum[:])
}

func Verify(publicKey []byte, signed, signatureHex, requestBody, responseBody string) error {
	if len(publicKey) != 32 {
		return ErrBadKey
	}
	sig, err := hex.DecodeString(strings.TrimPrefix(signatureHex, "0x"))
	if err != nil || len(sig) != 64 {
		return ErrBadSignature
	}
	if !ed25519.Verify(publicKey, []byte(signed), sig) {
		return ErrForged
	}
	if !strings.Contains(signed, "sha256:"+HashHex(requestBody)) {
		return ErrNoRequest
	}
	if !strings.Contains(signed, "sha256:"+HashHex(responseBody)) {
		return ErrNoResponse
	}
	return nil
}
