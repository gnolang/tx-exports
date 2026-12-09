// Package xid holds the pure, stateless parts of Callsign: X (Twitter) id
// handling, handle normalization, the attestation message format and the
// ed25519 quorum check. Nothing here talks to the network: an X id carries
// its own creation time, so account age and tweet age are computed with
// arithmetic alone.
package xid

import (
	"crypto/ed25519"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
)

// TwitterEpochMs is the snowflake epoch (2010-11-04T01:42:54.657Z).
const TwitterEpochMs int64 = 1288834974657

// legacyIDLimit separates sequential pre-snowflake ids from snowflake ids.
// Every snowflake id minted since the scheme started is far above it.
const legacyIDLimit uint64 = 1_000_000_000_000_000

var (
	ErrBadID         = errors.New("xid: id must be a decimal uint64")
	ErrBadHandle     = errors.New("xid: handle must be 1-15 chars of a-z, 0-9 or _")
	ErrBadSigFormat  = errors.New("xid: signatures must be pubhex:sighex pairs separated by commas")
	ErrQuorumNotMet  = errors.New("xid: not enough valid signatures from trusted attestors")
	ErrDuplicateSign = errors.New("xid: the same attestor signed twice")
)

// ParseID parses a decimal X id (user id or tweet id).
func ParseID(s string) (uint64, error) {
	if s == "" || len(s) > 20 {
		return 0, ErrBadID
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, ErrBadID
		}
	}
	id, err := strconv.ParseUint(s, 10, 64)
	if err != nil || id == 0 {
		return 0, ErrBadID
	}
	return id, nil
}

// IsLegacy reports whether id predates snowflake ids (accounts created
// before November 2010 carry sequential ids with no timestamp).
func IsLegacy(id uint64) bool {
	return id < legacyIDLimit
}

// CreatedAtMs returns the unix time in milliseconds encoded in a snowflake
// id. For a legacy id it returns TwitterEpochMs, which is a safe upper bound:
// the account is at least that old.
func CreatedAtMs(id uint64) int64 {
	if IsLegacy(id) {
		return TwitterEpochMs
	}
	return int64(id>>22) + TwitterEpochMs
}

// CreatedAt returns the creation time of id in unix seconds.
func CreatedAt(id uint64) int64 {
	return CreatedAtMs(id) / 1000
}

// AgeDays returns how many whole days old id is at unix time now (seconds).
func AgeDays(id uint64, now int64) int64 {
	d := (now - CreatedAt(id)) / 86400
	if d < 0 {
		return 0
	}
	return d
}

// NormalizeHandle lowercases a handle, drops a leading '@' and checks X's
// handle rules (1 to 15 characters of letters, digits and underscore).
func NormalizeHandle(h string) (string, error) {
	h = strings.TrimSpace(h)
	h = strings.TrimPrefix(h, "@")
	h = strings.ToLower(h)
	if len(h) == 0 || len(h) > 15 {
		return "", ErrBadHandle
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_'
		if !ok {
			return "", ErrBadHandle
		}
	}
	return h, nil
}

// Name returns the namespaced form used across Gno.land, e.g. "alice@x".
func Name(handle string) string {
	return handle + "@x"
}

// LinkMessage is the exact byte string an attestor signs to say: X account
// uid (currently @handle) posted tweetID asking to be linked to addr. Chain
// id and realm path bind the signature to one deployment so it cannot be
// replayed elsewhere.
func LinkMessage(chainID, realmPath, uid, handle, addr, tweetID string, blue bool, iat int64) string {
	b := "0"
	if blue {
		b = "1"
	}
	return "callsign/v1|link|chain=" + chainID +
		"|realm=" + realmPath +
		"|uid=" + uid +
		"|handle=" + handle +
		"|addr=" + addr +
		"|tweet=" + tweetID +
		"|blue=" + b +
		"|iat=" + strconv.FormatInt(iat, 10)
}

// ResolveMessage is what an attestor signs to say: @handle is X account uid
// right now. Senders use it to address a tip to the permanent id, so a later
// rename or a squatter on the old handle cannot claim it.
func ResolveMessage(chainID, realmPath, uid, handle string, iat int64) string {
	return "callsign/v1|resolve|chain=" + chainID +
		"|realm=" + realmPath +
		"|uid=" + uid +
		"|handle=" + handle +
		"|iat=" + strconv.FormatInt(iat, 10)
}

// Signature is one attestor's ed25519 signature.
type Signature struct {
	PubKeyHex string
	Sig       []byte
	PubKey    []byte
}

// ParseSignatures parses "pubhex:sighex,pubhex:sighex".
func ParseSignatures(spec string) ([]Signature, error) {
	spec = strings.TrimSpace(spec)
	if spec == "" {
		return nil, ErrBadSigFormat
	}
	parts := strings.Split(spec, ",")
	if len(parts) > 16 {
		return nil, ErrBadSigFormat
	}
	out := make([]Signature, 0, len(parts))
	for _, p := range parts {
		kv := strings.Split(strings.TrimSpace(p), ":")
		if len(kv) != 2 {
			return nil, ErrBadSigFormat
		}
		pub, err := hex.DecodeString(kv[0])
		if err != nil || len(pub) != 32 {
			return nil, ErrBadSigFormat
		}
		sig, err := hex.DecodeString(kv[1])
		if err != nil || len(sig) != 64 {
			return nil, ErrBadSigFormat
		}
		out = append(out, Signature{PubKeyHex: strings.ToLower(kv[0]), Sig: sig, PubKey: pub})
	}
	return out, nil
}

// VerifyQuorum checks that at least threshold distinct trusted attestors
// signed msg. trusted is asked about each lowercase hex public key. It
// returns the keys that signed validly.
func VerifyQuorum(msg string, spec string, threshold int, trusted func(pubHex string) bool) ([]string, error) {
	if threshold < 1 {
		threshold = 1
	}
	sigs, err := ParseSignatures(spec)
	if err != nil {
		return nil, err
	}
	seen := map[string]bool{}
	var ok []string
	for _, s := range sigs {
		if seen[s.PubKeyHex] {
			return nil, ErrDuplicateSign
		}
		seen[s.PubKeyHex] = true
		if !trusted(s.PubKeyHex) {
			continue
		}
		if ed25519.Verify(s.PubKey, []byte(msg), s.Sig) {
			ok = append(ok, s.PubKeyHex)
		}
	}
	if len(ok) < threshold {
		return nil, ErrQuorumNotMet
	}
	return ok, nil
}
