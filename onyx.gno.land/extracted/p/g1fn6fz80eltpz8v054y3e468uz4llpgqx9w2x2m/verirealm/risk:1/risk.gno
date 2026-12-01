// Package risk provides deterministic on-chain security scoring, grade classification,
// and v1.0.0-rc.0 Gno security rule taxonomy for composable cross-realm trust checks.
//
// Any Gno realm can import this package to compute or format deterministic trust scorecards
// without external dependencies beyond Gno's standard library and p/nt/ufmt/v0.
package risk

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Severity levels for Gno realm security findings.
const (
	SeverityCritical = "CRITICAL"
	SeverityHigh     = "HIGH"
	SeverityMedium   = "MEDIUM"
	SeverityLow      = "LOW"
	SeverityInfo     = "INFO"
)

// Deduction weights per finding severity (starting from a baseline of 100).
const (
	WeightCritical = 30
	WeightHigh     = 18
	WeightMedium   = 8
	WeightLow      = 3
)

// RuleSpec describes one canonical v1.0.0-rc.0 Gno security rule in the VeriRealm taxonomy.
type RuleSpec struct {
	ID          string
	Severity    string
	Title       string
	Description string
	Mitigation  string
}

// Scorecard summarizes a deterministic security audit outcome for a Gno realm.
type Scorecard struct {
	Score        int
	Grade        string
	Critical     int
	High         int
	Medium       int
	Low          int
	PassedGuard  bool
}

// ComputeScore deterministically computes a 0..100 security score from severity counts.
func ComputeScore(critical, high, medium, low int) int {
	if critical < 0 {
		critical = 0
	}
	if high < 0 {
		high = 0
	}
	if medium < 0 {
		medium = 0
	}
	if low < 0 {
		low = 0
	}

	deduction := critical*WeightCritical + high*WeightHigh + medium*WeightMedium + low*WeightLow
	score := 100 - deduction
	if score < 0 {
		return 0
	}
	return score
}

// GradeForScore maps a 0..100 security score to a human-readable letter grade.
func GradeForScore(score int) string {
	switch {
	case score >= 95:
		return "A+"
	case score >= 88:
		return "A"
	case score >= 78:
		return "B"
	case score >= 65:
		return "C"
	case score >= 50:
		return "D"
	default:
		return "F"
	}
}

// Evaluate builds a complete Scorecard and checks whether it clears a minimum trust threshold.
func Evaluate(critical, high, medium, low, minScore int) Scorecard {
	s := ComputeScore(critical, high, medium, low)
	return Scorecard{
		Score:       s,
		Grade:       GradeForScore(s),
		Critical:    critical,
		High:        high,
		Medium:      medium,
		Low:         low,
		PassedGuard: s >= minScore && critical == 0,
	}
}

// TrustBadge returns a concise gnoweb-friendly status badge for a score & grade.
func TrustBadge(score int, grade string) string {
	switch {
	case score >= 88:
		return ufmt.Sprintf("[VERIFIED %s · %d/100]", grade, score)
	case score >= 65:
		return ufmt.Sprintf("[REVIEW %s · %d/100]", grade, score)
	default:
		return ufmt.Sprintf("[HIGH RISK %s · %d/100]", grade, score)
	}
}

// NormalizeRealmPath cleans and validates a Gno package/realm path.
func NormalizeRealmPath(raw string) string {
	p := strings.TrimSpace(raw)
	p = strings.TrimSuffix(p, "/")
	if !strings.HasPrefix(p, "gno.land/r/") && !strings.HasPrefix(p, "gno.land/p/") {
		panic("verirealm/risk: target path must start with gno.land/r/ or gno.land/p/")
	}
	if len(p) > 160 {
		panic("verirealm/risk: target path exceeds 160 chars")
	}
	return p
}

// FormatUGNOT renders a ugnot integer amount cleanly as GNOT (6 decimals trimmed).
func FormatUGNOT(ugnot int64) string {
	if ugnot <= 0 {
		return "0 GNOT"
	}
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return ufmt.Sprintf("%d GNOT", whole)
	}
	return ufmt.Sprintf("%d.%06d GNOT", whole, frac)
}

// CanonicalRules returns the 8 v1.0.0-rc.0 (onyx-1) Gno security rules audited by VeriRealm.
func CanonicalRules() []RuleSpec {
	return []RuleSpec{
		{
			ID:          "GNO-01",
			Severity:    SeverityCritical,
			Title:       "Irrevocable Banker Capability Persistence",
			Description: "Persisting a banker.Banker in package-level state or struct grants permanent spending authority with no expiry or revocation.",
			Mitigation:  "Mint banker.NewBanker(banker.BankerTypeRealmSend, cur) ephemerally inside the function scope and never store it.",
		},
		{
			ID:          "GNO-02",
			Severity:    SeverityCritical,
			Title:       "Untrusted Realm Capability (`cur`) Forwarding",
			Description: "Passing `cur realm` into untrusted external realms delegates caller and banker minting authority permanently.",
			Mitigation:  "Never forward `cur` to third-party packages; extract `cur.Previous().Address()` and pass plain addresses.",
		},
		{
			ID:          "GNO-03",
			Severity:    SeverityHigh,
			Title:       "Unguarded `chain/runtime/unsafe` Auth Stack-Walk",
			Description: "Using unsafe.OriginCaller() or unsafe.PreviousRealm() for access control without runtime.AssertOriginCall() enables cross-realm phishing.",
			Mitigation:  "Prefer `cur.Previous().Address()` on crossing functions, or pair unsafe calls with `runtime.AssertOriginCall()`.",
		},
		{
			ID:          "GNO-04",
			Severity:    SeverityHigh,
			Title:       "OriginSend TOCTOU Payment Verification Risk",
			Description: "Reading unsafe.OriginSend() without asserting both runtime.AssertOriginCall() and cur.Previous().IsUserCall() allows ephemeral maketx-run pre-consumption.",
			Mitigation:  "Always assert `runtime.AssertOriginCall()` and `cur.Previous().IsUserCall()` before trusting `unsafe.OriginSend()`.",
		},
		{
			ID:          "GNO-05",
			Severity:    SeverityMedium,
			Title:       "Deprecated Legacy `std` Import Debt",
			Description: "Importing legacy \"std\" instead of v1.0.0-rc.0 \"chain\", \"chain/runtime\", and \"chain/banker\" breaks modern capability safety.",
			Mitigation:  "Migrate to `chain`, `chain/runtime`, `chain/banker`, and versioned `gno.land/p/nt/*/v0` packages.",
		},
		{
			ID:          "GNO-06",
			Severity:    SeverityMedium,
			Title:       "Unbounded Slice Mutation / Gas DoS",
			Description: "Linearly scanning or appending unbounded slices in public entrypoints risks gas exhaustion on high-traffic realms.",
			Mitigation:  "Index records with `gno.land/p/nt/avl/v0` trees and enforce pagination caps on Render() and query loops.",
		},
		{
			ID:          "GNO-07",
			Severity:    SeverityLow,
			Title:       "Missing On-Chain Event Telemetry (`chain.Emit`)",
			Description: "State-changing financial or governance functions without `chain.Emit` are opaque to indexers, watchdogs, and AI agents.",
			Mitigation:  "Emit structured `chain.Emit(eventType, k, v, ...)` logs on every state mutation.",
		},
		{
			ID:          "GNO-08",
			Severity:    SeverityInfo,
			Title:       "Missing Human-Auditable `Render(string)` View",
			Description: "Public realms without `Render(path string) string` cannot be inspected cleanly via `gnoweb` or `gnomcp`.",
			Mitigation:  "Expose a clean Markdown `Render(path string) string` dashboard showing state, permissions, and invariants.",
		},
	}
}
