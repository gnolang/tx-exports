package bip32proof

import (
	"crypto/bech32"
)

func ser32(i uint32) []byte { return []byte{byte(i >> 24), byte(i >> 16), byte(i >> 8), byte(i)} }

// ckdPub performs one BIP-32 non-hardened public child derivation (CKDpub):
// I = HMAC-SHA512(chain, serP(parent) || ser32(index)); child = parse256(I_L)*G + parent.
// ok=false when index is hardened, I_L >= n, or the child is the point at infinity.
func ckdPub(parent Aff, chainCode []byte, index uint32) (Aff, []byte, bool) {
	if index >= 0x80000000 || len(chainCode) != 32 || parent.inf {
		return Aff{}, nil, false
	}
	msg := make([]byte, 37)
	copy(msg, compressPt(parent))
	copy(msg[33:], ser32(index))
	I := HmacSHA512(chainCode, msg)
	t := feFromBytes(I[:32])
	if !feLess(t, fn) {
		return Aff{}, nil, false
	}
	child := affAdd(mulGW(t), parent)
	if child.inf {
		return Aff{}, nil, false
	}
	return child, append([]byte(nil), I[32:]...), true
}

// ckdPrivHardened: I = HMAC(c, 0x00 || ser256(k) || ser32(0x80000000+i)); k' = I_L + k mod n.
func ckdPrivHardened(k fe, c []byte, i uint32) (fe, []byte, bool) {
	if i >= 0x80000000 {
		return fe{}, nil, false
	}
	msg := make([]byte, 37)
	copy(msg[1:33], feBytes(k))
	copy(msg[33:], ser32(0x80000000+i))
	I := HmacSHA512(c, msg)
	il := feFromBytes(I[:32])
	if !feLess(il, fn) {
		return fe{}, nil, false
	}
	k2 := scalarAdd(il, k)
	if feIsZero(k2) {
		return fe{}, nil, false
	}
	return k2, append([]byte(nil), I[32:]...), true
}

// aminoPrefix = amino Any wrapper for /tm.PubKeySecp256k1 + 0x12 0x23 0x0a 0x21 (len-prefixed 33-byte key).
var aminoPrefix = []byte{0x0a, 0x13, 0x2f, 0x74, 0x6d, 0x2e, 0x50, 0x75, 0x62, 0x4b, 0x65, 0x79, 0x53, 0x65, 0x63, 0x70, 0x32, 0x35, 0x36, 0x6b, 0x31, 0x12, 0x23, 0x0a, 0x21}

// Gpub returns the bech32 "gpub1..." encoding of a compressed secp256k1 key.
func Gpub(pub33 []byte) (string, error) {
	return bech32.EncodeFromBase256("gpub", append(append([]byte(nil), aminoPrefix...), pub33...))
}
