package receipt

import (
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"errors"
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

func names(signed, hash string, at int) bool {
	want := "sha256:" + hash
	return at >= 0 && at+len(want) <= len(signed) && signed[at:at+len(want)] == want
}

func Verify(publicKey []byte, signed, signatureHex, requestHash string, requestAt int, responseHash string, responseAt int) error {
	if len(publicKey) != 32 {
		return ErrBadKey
	}
	if len(signatureHex) > 1 && signatureHex[:2] == "0x" {
		signatureHex = signatureHex[2:]
	}
	sig, err := hex.DecodeString(signatureHex)
	if err != nil || len(sig) != 64 {
		return ErrBadSignature
	}
	if !ed25519.Verify(publicKey, []byte(signed), sig) {
		return ErrForged
	}
	if !names(signed, requestHash, requestAt) {
		return ErrNoRequest
	}
	if !names(signed, responseHash, responseAt) {
		return ErrNoResponse
	}
	return nil
}
