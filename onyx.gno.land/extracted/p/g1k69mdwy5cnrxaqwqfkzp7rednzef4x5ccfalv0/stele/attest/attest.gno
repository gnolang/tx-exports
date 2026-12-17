// Package attest verifies witness signatures on Stele receipts.
package attest

import (
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"unicode/utf8"
)

const Version = "stele/v2"

// Digest builds the signed digest defined in docs/CONTRACT.md.
// The realm supplies the chain ID and realm path and enforces window timing.
func Digest(chainID, realmPath string, captureID uint64, windowStart int64, status uint8, normVersion string, textHash [32]byte) ([32]byte, error) {
	for _, field := range []string{chainID, realmPath, normVersion} {
		if len(field) > 65535 || !utf8.ValidString(field) {
			return [32]byte{}, errors.New("invalid signed string")
		}
	}
	if status < 1 || status > 3 {
		return [32]byte{}, errors.New("invalid receipt status")
	}
	if status != 1 && textHash != ([32]byte{}) {
		return [32]byte{}, errors.New("unavailable text must have a zero hash")
	}

	message := appendString([]byte(Version), chainID)
	message = appendString(message, realmPath)
	message = binary.BigEndian.AppendUint64(message, captureID)
	message = binary.BigEndian.AppendUint64(message, uint64(windowStart))
	message = append(message, status)
	message = appendString(message, normVersion)
	message = append(message, textHash[:]...)
	return sha256.Sum256(message), nil
}

func appendString(message []byte, s string) []byte {
	message = binary.BigEndian.AppendUint16(message, uint16(len(s)))
	return append(message, []byte(s)...)
}

// Verify checks one signature. The caller determines witness eligibility.
func Verify(pubkey [32]byte, digest [32]byte, signature [64]byte) bool {
	return ed25519.Verify(pubkey[:], digest[:], signature[:])
}

// SignedVersion is one version of a receipt signed by a witness, as passed to
// ReportEquivocation.
type SignedVersion struct {
	Status      uint8
	NormVersion string
	TextHash    [32]byte
	Signature   [64]byte
}

// ParseSignedVersion decodes status (1) || normVersion length (2, big-endian)
// || normVersion || textHash (32) || signature (64).
func ParseSignedVersion(b []byte) (SignedVersion, error) {
	if len(b) < 3 {
		return SignedVersion{}, errors.New("signed version is too short")
	}
	n := int(binary.BigEndian.Uint16(b[1:3]))
	if len(b) != 3+n+32+64 {
		return SignedVersion{}, errors.New("signed version has the wrong length")
	}
	v := SignedVersion{Status: b[0], NormVersion: string(b[3 : 3+n])}
	copy(v.TextHash[:], b[3+n:3+n+32])
	copy(v.Signature[:], b[3+n+32:])
	return v, nil
}
