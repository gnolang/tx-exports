// Package bip32proof verifies, in pure deterministic Gno, key relationships that
// a realm needs for "my key is public, my coins are not" custody:
//
//   - BIP-32 public derivation from an ACCOUNT-level xpub (VerifyXpub),
//   - knowledge of the COIN-level (m/44'/118') extended private key whose
//     hardened account child and non-hardened /0/index descendants give an
//     address (VerifyAncestor, AccountXpubFromAncestor),
//   - secp256k1 ECDSA verification (VerifyECDSA),
//   - the gno.land address of a compressed secp256k1 key (AddressFromPub).
//
// Everything is pure arithmetic (SHA-512, HMAC-SHA512, secp256k1 with a w=4
// fixed-window table for G). No function panics on malformed input.
package bip32proof

import (
	"chain"
	"errors"
)

// AddressFromPub returns the gno.land address (g1...) of a 33-byte compressed
// secp256k1 public key, or the empty address if the key is not a valid
// compressed point on the curve.
func AddressFromPub(pub33 []byte) address {
	if _, ok := decompress(pub33); !ok {
		return ""
	}
	g, err := Gpub(pub33)
	if err != nil {
		return ""
	}
	a, err := chain.PubKeyAddress(g)
	if err != nil {
		return ""
	}
	return a
}

// CKDpub returns the BIP-32 non-hardened public child (pub33, chain32) of a
// parent extended public key. index must be < 2^31.
func CKDpub(pub33, chain32 []byte, index uint32) ([]byte, []byte, error) {
	if len(chain32) != 32 {
		return nil, nil, errors.New("chain code must be 32 bytes")
	}
	p, ok := decompress(pub33)
	if !ok {
		return nil, nil, errors.New("invalid compressed public key")
	}
	if index >= 0x80000000 {
		return nil, nil, errors.New("hardened index cannot be derived from a public key")
	}
	c, cc, ok := ckdPub(p, chain32, index)
	if !ok {
		return nil, nil, errors.New("invalid child (BIP-32 skip case)")
	}
	return compressPt(c), cc, nil
}

// verifyXpubAddr derives /0/index from an account-level xpub and compares addresses.
func verifyXpubAddr(pub33, chain32 []byte, index uint32, addr address) error {
	if len(chain32) != 32 {
		return errors.New("chain code must be 32 bytes")
	}
	if index >= 0x80000000 {
		return errors.New("index must be non-hardened (< 2^31)")
	}
	p, ok := decompress(pub33)
	if !ok {
		return errors.New("invalid compressed public key")
	}
	p1, c1, ok := ckdPub(p, chain32, 0)
	if !ok {
		return errors.New("invalid child at /0")
	}
	p2, _, ok := ckdPub(p1, c1, index)
	if !ok {
		return errors.New("invalid child at /index")
	}
	if AddressFromPub(compressPt(p2)) != addr || addr == "" {
		return errors.New("address mismatch")
	}
	return nil
}

// VerifyXpub checks that the address addr is the BIP-32 account-level xpub
// (pub33, chain32) derived at /0/index, i.e. m/44'/118'/account'/0/index.
// It returns nil on success. index must be < 2^31.
func VerifyXpub(pub33, chain32 []byte, index uint32, addr address) error {
	return verifyXpubAddr(pub33, chain32, index, addr)
}

// AccountXpubFromAncestor derives the account-level extended public key
// (pub33, chain32) at m/44'/118'/account' from the COIN-level (m/44'/118')
// extended private key (k32, c32), using one hardened CKDpriv step.
func AccountXpubFromAncestor(k32, c32 []byte, account uint32) (pub33, chain32 []byte, err error) {
	if len(k32) != 32 || len(c32) != 32 {
		return nil, nil, errors.New("key and chain code must be 32 bytes")
	}
	if account >= 0x80000000 {
		return nil, nil, errors.New("account must be < 2^31")
	}
	k := feFromBytes(k32)
	if feIsZero(k) || !feLess(k, fn) {
		return nil, nil, errors.New("private key out of range")
	}
	ka, ca, ok := ckdPrivHardened(k, c32, account)
	if !ok {
		return nil, nil, errors.New("invalid hardened child (BIP-32 skip case)")
	}
	K := mulGW(ka)
	if K.inf {
		return nil, nil, errors.New("invalid account key")
	}
	return compressPt(K), ca, nil
}

// VerifyAncestor checks knowledge of the coin-level (m/44'/118') extended
// private key (k32, c32): it derives the hardened account', then /0 and
// /index with public derivation, and compares the resulting address.
// NOTE: k32/c32 are private key material; revealing them on chain burns every
// address under m/44'/118'. See README.
func VerifyAncestor(k32, c32 []byte, account, index uint32, addr address) error {
	pub, ch, err := AccountXpubFromAncestor(k32, c32, account)
	if err != nil {
		return err
	}
	return verifyXpubAddr(pub, ch, index, addr)
}

// VerifyECDSA verifies a secp256k1 ECDSA signature sig64 = r||s (32 bytes each,
// big-endian) over the 32-byte message hash with the compressed public key
// pub33. r and s must be in [1, n-1]; high-S signatures are accepted.
// Returns false (never panics) on any malformed input.
func VerifyECDSA(pub33, hash32, sig64 []byte) bool {
	if len(pub33) != 33 || len(hash32) != 32 || len(sig64) != 64 {
		return false
	}
	q, ok := decompress(pub33)
	if !ok {
		return false
	}
	r := feFromBytes(sig64[:32])
	s := feFromBytes(sig64[32:])
	if feIsZero(r) || !feLess(r, fn) || feIsZero(s) || !feLess(s, fn) {
		return false
	}
	z := feFromBytes(hash32)
	if !feLess(z, fn) {
		z = feRawSub(z, fn) // 2^256 < 2n, one subtraction suffices
	}
	w := scInv(s)
	u1 := scMul(z, w)
	u2 := scMul(r, w)
	R := affAdd(mulGW(u1), mulPoint(u2, q))
	if R.inf {
		return false
	}
	x := R.x
	if !feLess(x, fn) {
		x = feRawSub(x, fn) // p < 2n
	}
	return x == r
}
