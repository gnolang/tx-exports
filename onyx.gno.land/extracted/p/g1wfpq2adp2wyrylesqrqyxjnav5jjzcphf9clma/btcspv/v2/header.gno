// Package btcspv verifies Bitcoin block headers and Merkle inclusion proofs.
//
// It holds no state: every function is pure, so any realm can import it to
// check Bitcoin data without trusting a third party.
package btcspv

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"errors"

	u256 "gno.land/p/onbloc/uint256/v0"
)

// HeaderSize is the serialized size of a Bitcoin block header.
const HeaderSize = 80

var (
	ErrHeaderSize   = errors.New("btcspv: header must be 80 bytes")
	ErrBadBits      = errors.New("btcspv: invalid compact target")
	ErrAboveLimit   = errors.New("btcspv: target above proof-of-work limit")
	ErrInsufficient = errors.New("btcspv: hash does not meet target")
)

// Hash is a double-SHA256 digest in internal (little-endian) byte order,
// the order Bitcoin uses on the wire and inside headers.
type Hash [32]byte

// Hex returns the hash in display order, as block explorers show it.
func (h Hash) Hex() string {
	var r [32]byte
	for i := 0; i < 32; i++ {
		r[i] = h[31-i]
	}
	return hex.EncodeToString(r[:])
}

// HashFromHex parses a display-order hex hash.
func HashFromHex(s string) (Hash, error) {
	var h Hash
	b, err := hex.DecodeString(s)
	if err != nil {
		return h, err
	}
	if len(b) != 32 {
		return h, errors.New("btcspv: hash must be 32 bytes")
	}
	for i := 0; i < 32; i++ {
		h[i] = b[31-i]
	}
	return h, nil
}

// Uint returns the hash as a 256-bit integer, for comparison with a target.
func (h Hash) Uint() *u256.Uint {
	var be [32]byte
	for i := 0; i < 32; i++ {
		be[i] = h[31-i]
	}
	return new(u256.Uint).SetBytes(be[:])
}

// DoubleSHA256 is Bitcoin's hash function.
func DoubleSHA256(b []byte) Hash {
	first := sha256.Sum256(b)
	return Hash(sha256.Sum256(first[:]))
}

// Header is a parsed Bitcoin block header.
type Header struct {
	Version    int32
	PrevHash   Hash
	MerkleRoot Hash
	Time       uint32
	Bits       uint32
	Nonce      uint32
	Hash       Hash
}

// ParseHeader decodes an 80-byte header and computes its hash.
func ParseHeader(raw []byte) (Header, error) {
	var h Header
	if len(raw) != HeaderSize {
		return h, ErrHeaderSize
	}
	h.Version = int32(binary.LittleEndian.Uint32(raw[0:4]))
	copy(h.PrevHash[:], raw[4:36])
	copy(h.MerkleRoot[:], raw[36:68])
	h.Time = binary.LittleEndian.Uint32(raw[68:72])
	h.Bits = binary.LittleEndian.Uint32(raw[72:76])
	h.Nonce = binary.LittleEndian.Uint32(raw[76:80])
	h.Hash = DoubleSHA256(raw)
	return h, nil
}

// CheckProofOfWork verifies that the header's hash meets its own claimed
// target and that the target is within the network's limit. It does not
// check that the claimed target is the right one for this height: the
// caller (a relay that knows the chain) must do that.
func CheckProofOfWork(h Header, p Params) error {
	target, err := CompactToTarget(h.Bits)
	if err != nil {
		return err
	}
	if target.IsZero() || target.Gt(p.PowLimit) {
		return ErrAboveLimit
	}
	if h.Hash.Uint().Gt(target) {
		return ErrInsufficient
	}
	return nil
}
