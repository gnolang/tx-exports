// Package score implements deterministic quality scoring for realm reports.
// It is a pure package: no state, no realm imports, safe to reuse from any realm.
package score

import (
	"crypto/sha256"
	"strconv"
	"strings"
)

// Dimensions of a quality report. Each score is an integer 0..100.
// Keeping integers (not floats) makes scoring identical across every node.
type Report struct {
	Subject       string // realm package path being scored, e.g. gno.land/r/x/realm
	Reviewer      string // g1 address of the reviewer
	Tests         int    // test suite presence + coverage signals
	Docs          int    // README and inline documentation
	Repro         int    // reproducibility: public repo + one-command demo
	Deployment    int    // live on testnet or mainnet
	Note          string // free-form rationale, included in fingerprint
	RunID         string // caller-supplied id; excluded from fingerprint
	CreatedAt     int64  // unix seconds; excluded from fingerprint
}

// Weights sum to 100. Tests and Repro carry the most weight because they are
// the two signals that can be verified without trusting the reviewer.
const (
	wTests      = 30
	wDocs       = 15
	wRepro      = 25
	wDeployment = 30
)

// Clamp keeps a dimension inside [0, 100]. Out-of-range values are invalid
// input, not an error: clamping makes the score deterministic and bounded.
func Clamp(v int) int {
	if v < 0 {
		return 0
	}
	if v > 100 {
		return 100
	}
	return v
}

// Total computes the weighted quality score in [0, 100].
func Total(r Report) int {
	t := Clamp(r.Tests)
	d := Clamp(r.Docs)
	p := Clamp(r.Repro)
	dep := Clamp(r.Deployment)
	return (t*wTests + d*wDocs + p*wRepro + dep*wDeployment) / 100
}

// canonical builds a stable string for hashing. Field order is fixed and
// dynamic fields (RunID, CreatedAt) are excluded, so re-running the same
// evaluation yields the same fingerprint. A length-prefix avoids ambiguity
// when a field contains the separator character.
func canonical(r Report) string {
	var b strings.Builder
	writeField(&b, "subject", r.Subject)
	writeField(&b, "reviewer", r.Reviewer)
	writeField(&b, "tests", strconv.Itoa(Clamp(r.Tests)))
	writeField(&b, "docs", strconv.Itoa(Clamp(r.Docs)))
	writeField(&b, "repro", strconv.Itoa(Clamp(r.Repro)))
	writeField(&b, "deployment", strconv.Itoa(Clamp(r.Deployment)))
	writeField(&b, "note", r.Note)
	return b.String()
}

func writeField(b *strings.Builder, key, value string) {
	b.WriteString(key)
	b.WriteByte('=')
	b.WriteString(strconv.Itoa(len(value)))
	b.WriteByte(':')
	b.WriteString(value)
	b.WriteByte('|')
}

// hex encodes bytes with lowercase characters. Written locally so this
// package depends only on crypto/sha256, strconv and strings.
func hex(buf []byte) string {
	const digits = "0123456789abcdef"
	var b strings.Builder
	b.Grow(len(buf) * 2)
	for _, c := range buf {
		b.WriteByte(digits[c>>4])
		b.WriteByte(digits[c&0x0f])
	}
	return b.String()
}

// Fingerprint returns the SHA-256 of the canonical report.
func Fingerprint(r Report) string {
	sum := sha256.Sum256([]byte(canonical(r)))
	return hex(sum[:])
}

// Verdict maps a score to a plain-language band.
func Verdict(total int) string {
	t := Clamp(total)
	switch {
	case t >= 80:
		return "strong"
	case t >= 60:
		return "usable"
	case t >= 40:
		return "early"
	default:
		return "thin"
	}
}

// Drift reports whether two scores differ by more than maxDelta.
// Used to flag a reviewer whose assessment moved sharply between runs.
func Drift(a, b, maxDelta int) bool {
	if maxDelta < 0 {
		maxDelta = 0
	}
	d := a - b
	if d < 0 {
		d = -d
	}
	return d > maxDelta
}
