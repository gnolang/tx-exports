// Package commitreveal provides domain-separated, length-prefixed SHA-256 commit-reveal
// primitives, deterministic seed derivation, and round lifecycle tracking for Gno realms.
package commitreveal_v5

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

const (
	DomainPrefix  = "ironhearth:cr:v1"
	MinSaltLength = 4
)

func lenPrefix(s string) string {
	return strconv.Itoa(len(s)) + ":" + s
}

// CanonicalPreimage constructs an unambiguous length-prefixed preimage to prevent
// delimiter-collision and cross-domain/cross-actor replay attacks.
func CanonicalPreimage(domain, actor, payload, salt string) string {
	return DomainPrefix + "|" + lenPrefix(domain) + "|" + lenPrefix(actor) + "|" + lenPrefix(payload) + "|" + lenPrefix(salt)
}

// ComputeDigest hashes the canonical preimage with SHA-256 and returns lowercase 64-char hex.
func ComputeDigest(domain, actor, payload, salt string) string {
	sum := sha256.Sum256([]byte(CanonicalPreimage(domain, actor, payload, salt)))
	return hex.EncodeToString(sum[:])
}

// IsValidHexDigest returns true if h is a valid 64-character hex-encoded SHA-256 digest.
func IsValidHexDigest(h string) bool {
	clean := strings.TrimSpace(h)
	if len(clean) != 64 {
		return false
	}
	_, err := hex.DecodeString(clean)
	return err == nil
}

// ConstantTimeEqualBytes compares two byte slices without early return on mismatch.
func ConstantTimeEqualBytes(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	var diff byte
	for i := 0; i < len(a); i++ {
		diff |= a[i] ^ b[i]
	}
	return diff == 0
}

// VerifyDigest validates expectedHex against the SHA-256 of (domain, actor, payload, salt)
// in constant time over the decoded 32-byte digests.
func VerifyDigest(expectedHex, domain, actor, payload, salt string) bool {
	clean := strings.ToLower(strings.TrimSpace(expectedHex))
	if len(clean) != 64 {
		return false
	}
	expectedBytes, err := hex.DecodeString(clean)
	if err != nil || len(expectedBytes) != 32 {
		return false
	}
	sum := sha256.Sum256([]byte(CanonicalPreimage(domain, actor, payload, salt)))
	return ConstantTimeEqualBytes(expectedBytes, sum[:])
}

// DeriveSeed deterministically folds length-prefixed revealed secrets and blockHeight
// into a 32-byte pseudorandom seed.
func DeriveSeed(secrets []string, blockHeight int64) [32]byte {
	var sb strings.Builder
	sb.WriteString(DomainPrefix)
	sb.WriteString("|seed|")
	sb.WriteString(strconv.FormatInt(blockHeight, 10))
	sb.WriteString("|")
	sb.WriteString(strconv.Itoa(len(secrets)))
	for _, s := range secrets {
		sb.WriteString("|")
		sb.WriteString(lenPrefix(s))
	}
	return sha256.Sum256([]byte(sb.String()))
}

// SelectIndex maps a 32-byte seed uniformly into [0, n). Panics if n <= 0.
func SelectIndex(seed [32]byte, n int) int {
	if n <= 0 {
		panic("commitreveal: n must be positive")
	}
	var lo, hi uint64
	for i := 0; i < 8; i++ {
		lo = (lo << 8) | uint64(seed[i])
		hi = (hi << 8) | uint64(seed[i+8])
	}
	combined := lo ^ hi
	return int(combined % uint64(n))
}

type Entry struct {
	Actor       string
	DigestHex   string
	CommitBlock int64
	Revealed    bool
	Payload     string
	RevealBlock int64
}

// Round tracks one deterministic commit-reveal cycle using sorted slice storage.
type Round struct {
	Domain         string
	CommitDeadline int64
	RevealDeadline int64
	entries        []Entry
}

// NewRound initializes a Round with inclusive CommitDeadline and RevealDeadline block heights.
func NewRound(domain string, commitDeadline, revealDeadline int64) *Round {
	if strings.TrimSpace(domain) == "" {
		panic("commitreveal: domain must not be empty")
	}
	if revealDeadline < commitDeadline {
		panic("commitreveal: revealDeadline must be >= commitDeadline")
	}
	return &Round{
		Domain:         domain,
		CommitDeadline: commitDeadline,
		RevealDeadline: revealDeadline,
	}
}

func (r *Round) findIndex(actor string) int {
	for i := range r.entries {
		if r.entries[i].Actor == actor {
			return i
		}
	}
	return -1
}

// Commit records an actor's 64-hex SHA-256 commitment before CommitDeadline.
func (r *Round) Commit(actor, digestHex string, height int64) {
	if actor == "" {
		panic("commitreveal: actor must not be empty")
	}
	if height > r.CommitDeadline {
		panic("commitreveal: commit window closed")
	}
	cleanHex := strings.ToLower(strings.TrimSpace(digestHex))
	if !IsValidHexDigest(cleanHex) {
		panic("commitreveal: invalid 64-char hex digest")
	}
	if r.findIndex(actor) >= 0 {
		panic("commitreveal: actor already committed")
	}

	e := Entry{
		Actor:       actor,
		DigestHex:   cleanHex,
		CommitBlock: height,
	}
	pos := len(r.entries)
	for i := range r.entries {
		if e.Actor < r.entries[i].Actor {
			pos = i
			break
		}
	}
	r.entries = append(r.entries, Entry{})
	for j := len(r.entries) - 1; j > pos; j-- {
		r.entries[j] = r.entries[j-1]
	}
	r.entries[pos] = e
}

// Reveal verifies and records an actor's payload and salt before RevealDeadline.
func (r *Round) Reveal(actor, payload, salt string, height int64) {
	if height > r.RevealDeadline {
		panic("commitreveal: reveal window closed")
	}
	if len(salt) < MinSaltLength {
		panic("commitreveal: salt must be at least 4 characters")
	}
	idx := r.findIndex(actor)
	if idx < 0 {
		panic("commitreveal: no commitment found for actor")
	}
	if r.entries[idx].Revealed {
		panic("commitreveal: actor already revealed")
	}
	if !VerifyDigest(r.entries[idx].DigestHex, r.Domain, actor, payload, salt) {
		panic("commitreveal: digest mismatch")
	}
	r.entries[idx].Revealed = true
	r.entries[idx].Payload = payload
	r.entries[idx].RevealBlock = height
}

func (r *Round) HasCommitted(actor string) bool {
	return r.findIndex(actor) >= 0
}

func (r *Round) HasRevealed(actor string) bool {
	idx := r.findIndex(actor)
	return idx >= 0 && r.entries[idx].Revealed
}

func (r *Round) RevealedPayload(actor string) (string, bool) {
	idx := r.findIndex(actor)
	if idx < 0 || !r.entries[idx].Revealed {
		return "", false
	}
	return r.entries[idx].Payload, true
}

func (r *Round) CommitCount() int {
	return len(r.entries)
}

func (r *Round) RevealCount() int {
	n := 0
	for i := range r.entries {
		if r.entries[i].Revealed {
			n++
		}
	}
	return n
}

// Unrevealed returns the subset of actors that failed to both commit and reveal.
func (r *Round) Unrevealed(actors []string) []string {
	var out []string
	for _, a := range actors {
		if !r.HasRevealed(a) {
			out = append(out, a)
		}
	}
	return out
}
