// Package webauthn implements W3C WebAuthn Level 2/3 assertion parsing and
// cryptographic verification over NIST P-256 (ES256) for Gno.land v1.8.1.
package webauthn

import (
	"encoding/binary"
	"errors"
)

const (
	minAuthDataLen = 37

	flagUP byte = 0x01 // User Present
	flagUV byte = 0x04 // User Verified (biometric / PIN)
	flagBE byte = 0x08 // Backup Eligibility
	flagBS byte = 0x10 // Backup State
	flagAT byte = 0x40 // Attested Credential Data included
	flagED byte = 0x80 // Extension Data included
)

// AuthData holds the parsed fields of a W3C WebAuthn authenticatorData binary buffer.
type AuthData struct {
	RPIDHash  [32]byte
	Flags     byte
	SignCount uint32
	UP        bool
	UV        bool
	BE        bool
	BS        bool
	AT        bool
	ED        bool
}

// ParseAuthData parses the fixed 37-byte header of WebAuthn authenticatorData.
func ParseAuthData(raw []byte) (AuthData, error) {
	if len(raw) < minAuthDataLen {
		return AuthData{}, errors.New("webauthn: authenticatorData shorter than 37 bytes")
	}
	var ad AuthData
	copy(ad.RPIDHash[:], raw[0:32])
	ad.Flags = raw[32]
	ad.SignCount = binary.BigEndian.Uint32(raw[33:37])
	ad.UP = (ad.Flags & flagUP) != 0
	ad.UV = (ad.Flags & flagUV) != 0
	ad.BE = (ad.Flags & flagBE) != 0
	ad.BS = (ad.Flags & flagBS) != 0
	ad.AT = (ad.Flags & flagAT) != 0
	ad.ED = (ad.Flags & flagED) != 0
	return ad, nil
}
