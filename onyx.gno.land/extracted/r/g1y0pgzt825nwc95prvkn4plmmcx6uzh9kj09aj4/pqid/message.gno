package pqid

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"strconv"

	"gno.land/p/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/slhdsa"
)

// Context is the SLH-DSA context string (FIPS 205, Algorithm 22/24) of every
// signature this realm checks. It separates pqid signatures from any other
// use of the same SLH-DSA key. v3 marks the format that signs the identity's
// epoch and current key; no v1 or v2 signature verifies under it.
const Context = "pqid/v3"

// Actions. Each public function fixes its own actions; callers never choose
// them, so a signature made for one action cannot be presented to another.
const (
	ActionBind      = "bind"       // new key, address-bound identity
	ActionRegister  = "register"   // new key, standalone identity
	ActionRotate    = "rotate"     // current key agrees to the new key
	ActionRotateNew = "rotate-new" // new key proves possession for this identity
	ActionRevoke    = "revoke"     // current key
	ActionAuthorize = "authorize"  // current key, for the calling realm
)

// Parameter sets. The names are part of the signed key payloads.
const (
	ParamSHA2128s = "SLH-DSA-SHA2-128s"
	ParamSHA2128f = "SLH-DSA-SHA2-128f"
)

// Identity kinds.
const (
	KindAddress    = "address"    // ID is the bech32 address that called Bind
	KindStandalone = "standalone" // ID is derived from the first public key
)

// MaxPayload bounds the caller-supplied payload of Authorize. Verification
// cost grows with the message length (H_msg hashes the whole message).
const MaxPayload = 1024

// MaxDeadlineWindow is the furthest ahead, in blocks, that a signature's
// deadline may be: a deadline above the current height plus this window is
// refused, so a signature cannot stay usable for long. 28,800 blocks is one
// day at 3 s per block, the consensus.timeout_commit of the Gno.land test
// networks (misc/deployments/test13.gno.land and betanet in the Gno source).
// Blocks never come faster than timeout_commit allows, so on those networks
// the window is at least about a day; slower blocks make it longer.
const MaxDeadlineWindow = 28800

// standalonePrefix starts every standalone ID. A bech32 address on Gno.land
// starts with "g1", so the two kinds can never share an ID.
const standalonePrefix = "pq1"

// encodeMessage returns the exact bytes a post-quantum key signs:
//
//	msg = lp(chainID) || lp(pqid realm path) || lp(action) || lp(caller realm)
//	   || lp(id) || u64be(epoch) || keyID(32) || u64be(nonce)
//	   || u64be(deadline) || lp(payload)
//
// lp(x) = u32be(len(x)) || x. Every variable-length field carries its length,
// and the key ID is always 32 bytes, so no two different field tuples encode
// to the same bytes, whatever the fields contain. caller is the package path
// of the realm that called Authorize, and empty for the registry's own
// actions. epoch is the identity's rotation counter and keyID the SHA-256 of
// its current public key (for bind and register: 0 and the new key), so a
// signature made before a rotation never verifies after it, even if the
// identity later rotates back to the same key. deadline is the last block
// height at which the signature is accepted; callers check it before
// encoding.
func encodeMessage(action, caller, id string, epoch uint64, keyID []byte, nonce uint64, deadline int64, payload []byte) []byte {
	if len(keyID) != 32 {
		panic("pqid: key ID must be 32 bytes")
	}
	chainID := runtime.ChainID()
	size := 6*4 + len(chainID) + len(selfPath) + len(action) + len(caller) + len(id) + 8 + 32 + 16 + len(payload)
	b := make([]byte, 0, size)
	b = appendLP(b, []byte(chainID))
	b = appendLP(b, []byte(selfPath))
	b = appendLP(b, []byte(action))
	b = appendLP(b, []byte(caller))
	b = appendLP(b, []byte(id))
	b = appendU64(b, epoch)
	b = append(b, keyID...)
	b = appendU64(b, nonce)
	b = appendU64(b, uint64(deadline))
	b = appendLP(b, payload)
	return b
}

// keyHash is the 32-byte key ID that signed messages carry: SHA-256(pk).
// KeyID, the fingerprint shown on pages, is its first 8 bytes in hex.
func keyHash(pk []byte) []byte {
	h := sha256.Sum256(pk)
	return h[:]
}

// keyPayload is the payload of bind, register and both rotate signatures:
// lp(parameter set) || pk.
func keyPayload(paramSet string, pk []byte) []byte {
	b := make([]byte, 0, 4+len(paramSet)+len(pk))
	b = appendLP(b, []byte(paramSet))
	return append(b, pk...)
}

// standaloneID derives the ID of a standalone identity from its first key:
// "pq1" + hex(SHA-256(lp("sequoia/id") || lp(parameter set) || pk)), the
// full 256-bit hash (64 hex digits).
func standaloneID(paramSet string, pk []byte) string {
	b := appendLP(nil, []byte("sequoia/id"))
	h := sha256.Sum256(append(b, keyPayload(paramSet, pk)...))
	return standalonePrefix + hex.EncodeToString(h[:])
}

// standaloneHexLen is the number of hex digits after "pq1" in a standalone ID.
const standaloneHexLen = 64

func appendLP(b, x []byte) []byte {
	n := uint32(len(x))
	b = append(b, byte(n>>24), byte(n>>16), byte(n>>8), byte(n))
	return append(b, x...)
}

func appendU64(b []byte, v uint64) []byte {
	return append(b, byte(v>>56), byte(v>>48), byte(v>>40), byte(v>>32),
		byte(v>>24), byte(v>>16), byte(v>>8), byte(v))
}

// kindOf returns the kind of a well-formed ID, or panics. Standalone IDs are
// "pq1" and 64 lower-case hex digits; anything else must be a valid bech32
// address in its canonical lower-case form (records are keyed by the string,
// so a second spelling of one address would split its state).
func kindOf(id string) string {
	if len(id) >= len(standalonePrefix) && id[:len(standalonePrefix)] == standalonePrefix {
		if len(id) != len(standalonePrefix)+standaloneHexLen {
			panic("pqid: invalid standalone ID " + quote(id))
		}
		for i := len(standalonePrefix); i < len(id); i++ {
			c := id[i]
			if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
				panic("pqid: invalid standalone ID " + quote(id))
			}
		}
		return KindStandalone
	}
	if !address(id).IsValid() {
		panic("pqid: invalid ID " + quote(id) + " (want a g1... address or a pq1... standalone ID)")
	}
	for i := 0; i < len(id); i++ {
		if id[i] >= 'A' && id[i] <= 'Z' {
			panic("pqid: address must be lower case")
		}
	}
	return KindAddress
}

// checkDeadline panics unless a signature with this deadline is accepted at
// the current height h: the deadline is the last block height at which it is
// valid, and it may be at most MaxDeadlineWindow blocks ahead of h.
func checkDeadline(deadline int64) {
	h := runtime.ChainHeight()
	if deadline < h {
		panic("pqid: signature expired (deadline " + strconv.FormatInt(deadline, 10) +
			", height " + strconv.FormatInt(h, 10) + ")")
	}
	if deadline-h > MaxDeadlineWindow {
		panic("pqid: deadline " + strconv.FormatInt(deadline, 10) + " is more than " +
			strconv.Itoa(MaxDeadlineWindow) + " blocks after height " + strconv.FormatInt(h, 10))
	}
}

// sigSize returns the signature length of a parameter set, or panics.
func sigSize(paramSet string) int {
	switch paramSet {
	case ParamSHA2128s:
		return slhdsa.SignatureSize
	case ParamSHA2128f:
		return slhdsa.SignatureSize128f
	}
	panic("pqid: unknown parameter set " + quote(paramSet) + " (want " + ParamSHA2128s + " or " + ParamSHA2128f + ")")
}

// checkKey panics unless pk is a well-formed public key for paramSet.
func checkKey(paramSet string, pk []byte) {
	sigSize(paramSet)
	if len(pk) != slhdsa.PublicKeySize {
		panic("pqid: public key must be 32 bytes")
	}
}

// checkSigLen panics unless sig has the length of paramSet's signatures.
func checkSigLen(paramSet string, sig []byte) {
	if len(sig) != sigSize(paramSet) {
		panic("pqid: signature length does not match parameter set " + paramSet)
	}
}

// verify checks sig over msg under (paramSet, pk) with the pqid context.
// The caller has checked the signature length.
func verify(paramSet string, pk, msg, sig []byte) bool {
	if paramSet == ParamSHA2128f {
		return slhdsa.Verify128f(pk, msg, sig, []byte(Context))
	}
	return slhdsa.Verify(pk, msg, sig, []byte(Context))
}

// KeyID is a short fingerprint of a public key: the first 8 bytes of
// SHA-256(pk), in hex. It is for display only; signed messages carry all 32
// bytes.
func KeyID(pk []byte) string {
	return hex.EncodeToString(keyHash(pk)[:8])
}

// ShortID abbreviates an identity ID for dense lists that link to the full
// ID: the first 13 and the last 6 characters ("pq1" or "g1" and 10 or 11
// more, then 6), 64 bits of a standalone ID. Anyone can grind keys until an
// abbreviation looks like another's, so pages show the full ID wherever value
// or authority is at stake (balances, admins, council members), and an
// abbreviation must never be compared or trusted.
func ShortID(id string) string {
	if len(id) <= 22 {
		return id
	}
	return id[:13] + "..." + id[len(id)-6:]
}

func decodeB64(what, s string) []byte {
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil {
		panic("pqid: " + what + " is not valid base64")
	}
	return b
}

func encodeB64(b []byte) string { return base64.StdEncoding.EncodeToString(b) }

func quote(s string) string {
	if len(s) > 64 {
		s = s[:64] + "..."
	}
	return strconv.Quote(s)
}
