// Package receipt is the record format of the planned link between Arobi and gno.land (design:
// receipts-spec-v0.md). It fixes one canonical byte encoding for a payment or an anchor, the record's leaf hash, and an
// append-only accumulator over the leaves hashed as RFC 6962 / RFC 9162, so that a verifier outside the chain can check
// one receipt against one root, byte for byte the same in Gno, Go and TypeScript.
//
// Copyright (c) 2026 Arobi Technology Alliance, Inc. Proprietary and confidential until Arobi decides what is
// published. Prototype of 2026-11-11 for a test network; nothing here has been deployed.
package receipt

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"errors"
)

// Version is the encoding version every receipt carries. A changed encoding is a new version, never an edit of this one.
const Version uint8 = 1

// Domain opens every encoding, so these bytes can never be read as any other structure's bytes.
const Domain = "arobi-receipt-v1"

const (
	KindPay    = "pay"
	KindAnchor = "anchor"
)

// Receipt is one record in a realm's accumulator.
type Receipt struct {
	ChainID string   // the chain's id, "gnoland-1" on mainnet
	Realm   string   // the package path of the realm that wrote it; a verifier pins the path it trusts
	Kind    string   // KindPay or KindAnchor
	ID      uint64   // the realm's sequence, from 1
	Height  int64    // the block the record was written in
	Caller  string   // the address that called, in bech32
	OfferID string   // KindPay: the offer paid; KindAnchor: empty
	Amount  int64    // KindPay: ugnot paid; KindAnchor: the fee paid
	Digest  [32]byte // KindPay: the account commitment; KindAnchor: the anchored root
}

// Encode returns the canonical bytes: the domain, the version, then every field in order. A string is its length as 4
// bytes big-endian followed by its bytes; an integer is 8 bytes big-endian (two's complement for signed ones); the
// digest is its 32 bytes.
func (r Receipt) Encode() []byte {
	out := make([]byte, 0, 160)
	out = appendString(out, Domain)
	out = append(out, Version)
	out = appendString(out, r.ChainID)
	out = appendString(out, r.Realm)
	out = appendString(out, r.Kind)
	out = binary.BigEndian.AppendUint64(out, r.ID)
	out = binary.BigEndian.AppendUint64(out, uint64(r.Height))
	out = appendString(out, r.Caller)
	out = appendString(out, r.OfferID)
	out = binary.BigEndian.AppendUint64(out, uint64(r.Amount))
	out = append(out, r.Digest[:]...)
	return out
}

func appendString(out []byte, s string) []byte {
	out = binary.BigEndian.AppendUint32(out, uint32(len(s)))
	return append(out, []byte(s)...)
}

// LeafHash is the receipt's leaf in the accumulator: SHA-256(0x00 || Encode()).
func (r Receipt) LeafHash() [32]byte {
	return LeafHash(r.Encode())
}

// LeafHash is the RFC 6962 leaf hash of any bytes: SHA-256(0x00 || data).
func LeafHash(data []byte) [32]byte {
	buf := make([]byte, 0, 1+len(data))
	buf = append(buf, 0x00)
	buf = append(buf, data...)
	return sha256.Sum256(buf)
}

// NodeHash is the RFC 6962 interior node hash: SHA-256(0x01 || left || right).
func NodeHash(left, right [32]byte) [32]byte {
	buf := make([]byte, 0, 65)
	buf = append(buf, 0x01)
	buf = append(buf, left[:]...)
	buf = append(buf, right[:]...)
	return sha256.Sum256(buf)
}

var errDigest = errors.New("a digest is 64 lowercase hexadecimal characters")

// ParseDigest reads a digest written as 64 lowercase hexadecimal characters, the only form the realms accept.
func ParseDigest(s string) ([32]byte, error) {
	var d [32]byte
	if len(s) != 64 {
		return d, errDigest
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return d, errDigest
		}
	}
	b, err := hex.DecodeString(s)
	if err != nil {
		return d, errDigest
	}
	copy(d[:], b)
	return d, nil
}

// Hex writes a digest as 64 lowercase hexadecimal characters.
func Hex(d [32]byte) string {
	return hex.EncodeToString(d[:])
}
