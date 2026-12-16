package dkim

import "errors"

var (
	ErrBadKeyRecord = errors.New("dkim: malformed key record")
	ErrKeyRevoked   = errors.New("dkim: key revoked")
	ErrKeyType      = errors.New("dkim: unsupported key type")
	ErrKeyHash      = errors.New("dkim: key does not allow sha256")
	ErrKeyService   = errors.New("dkim: key not usable for email")
)

const (
	KeyRSA     = "rsa"
	KeyEd25519 = "ed25519"
)

// PublicKey is a parsed DKIM key record (RFC 6376 §3.6.1).
type PublicKey struct {
	KeyType string // "rsa" or "ed25519"
	N, E    []byte // RSA modulus and exponent, big-endian
	Ed25519 []byte // 32-byte Ed25519 public key
	Revoked bool   // p= was empty
	Strict  bool   // t=s: i= must use exactly the d= domain
	Testing bool   // t=y
}

// Bits returns the RSA modulus size, or 256 for Ed25519.
func (k *PublicKey) Bits() int {
	if k.KeyType == KeyEd25519 {
		return 256
	}
	return bitLen(k.N)
}

// ParseKeyRecord parses a DKIM key TXT record such as
// "v=DKIM1; k=rsa; p=MIIBIjANBg...". Strings split across several TXT
// character-strings must be joined by the caller first.
//
// A record with an empty p= is returned with Revoked set and a nil error, so
// callers can show the revocation; Verify refuses such keys.
func ParseKeyRecord(txt string) (*PublicKey, error) {
	tags, err := parseTags(txt)
	if err != nil {
		return nil, ErrBadKeyRecord
	}
	if len(tags) == 0 {
		return nil, ErrBadKeyRecord
	}
	k := &PublicKey{KeyType: KeyRSA}
	hasP := false
	var raw []byte // decoded p=, interpreted once k= is known
	for i, t := range tags {
		switch t.name {
		case "v":
			if i != 0 || t.value != "DKIM1" {
				return nil, ErrBadKeyRecord
			}
		case "k":
			switch t.value {
			case KeyRSA, KeyEd25519:
				k.KeyType = t.value
			default:
				return nil, ErrKeyType
			}
		case "h":
			if !listHas(t.value, "sha256") {
				return nil, ErrKeyHash
			}
		case "s":
			if !listHas(t.value, "email") && !listHas(t.value, "*") {
				return nil, ErrKeyService
			}
		case "t":
			if listHas(t.value, "s") {
				k.Strict = true
			}
			if listHas(t.value, "y") {
				k.Testing = true
			}
		case "p":
			hasP = true
			if t.value == "" {
				k.Revoked = true
				continue
			}
			raw, err = decodeBase64(t.value)
			if err != nil {
				return nil, ErrBadKeyRecord
			}
		}
	}
	if !hasP {
		return nil, ErrBadKeyRecord
	}
	if k.Revoked {
		return k, nil
	}
	if k.KeyType == KeyEd25519 {
		if len(raw) != 32 {
			return nil, ErrBadKeyRecord
		}
		k.Ed25519 = raw
		return k, nil
	}
	n, e, err := ParseRSAPublicKey(raw)
	if err != nil {
		return nil, err
	}
	k.N, k.E = n, e
	return k, nil
}
