// Package shipmarklogic holds the pure rules for Shipmark release
// attestations: version labels, content hashes and ordering checks.
// It has no chain state of its own so it can be unit tested in isolation.
package shipmarklogic

import (
	"errors"
	"strings"
)

// Attestation is one release attestation: a semantic-ish version label,
// the hex hash of the released artifact, and a free-text note.
type Attestation struct {
	Version string
	Hash    string
	Note    string
}

// Validate checks one attestation's fields.
func Validate(a Attestation) error {
	if strings.TrimSpace(a.Version) == "" {
		return errors.New("version must not be empty")
	}
	if len(a.Hash) != 64 {
		return errors.New("hash must be 64 hex characters (sha256)")
	}
	for _, c := range a.Hash {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return errors.New("hash must be lowercase hex")
		}
	}
	if len(a.Note) > 280 {
		return errors.New("note must be at most 280 characters")
	}
	return nil
}

// IsNewer reports whether version label b should be accepted after a:
// Shipmark keeps a simple rule — labels must strictly increase under
// dotted numeric comparison when both parse as dotted numbers, and any
// non-numeric label is accepted only if it differs from the previous one.
func IsNewer(prev, next string) bool {
	p, pok := parseDotted(prev)
	n, nok := parseDotted(next)
	if pok && nok {
		for i := 0; i < len(p) && i < len(n); i++ {
			if n[i] != p[i] {
				return n[i] > p[i]
			}
		}
		return len(n) > len(p)
	}
	return prev != next
}

func parseDotted(s string) ([]int, bool) {
	parts := strings.Split(s, ".")
	out := make([]int, 0, len(parts))
	for _, part := range parts {
		if part == "" {
			return nil, false
		}
		v := 0
		for _, c := range part {
			if c < '0' || c > '9' {
				return nil, false
			}
			v = v*10 + int(c-'0')
		}
		out = append(out, v)
	}
	return out, true
}
