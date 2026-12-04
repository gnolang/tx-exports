// Package tavernlens is a deterministic, stateless checker for Gno realm
// source code.
//
// Every rule is a pure predicate over the source text: the same source
// always yields the same findings. No chain state, no randomness, no
// network access. The rule set is versioned; reports pin RuleSetVersion.
package tavernlens

import "strings"

// RuleSetVersion identifies this exact set of rules. Bump it whenever a
// rule is added, removed, or redefined, so old reports stay reproducible.
const RuleSetVersion = "v0.1.0"

// Severity weights used by Score.
const (
	weightHigh   = 40
	weightMedium = 20
	weightLow    = 5
)

// Finding is one fired rule.
type Finding struct {
	ID       string
	Severity string
	Detail   string
}

// RuleTL001 fires when the source sends funds to the transaction origin.
// OriginSend hands the destination to whoever originated the call chain,
// which is a classic fund-redirection trap in realms that move coins.
func RuleTL001(src string) bool {
	return strings.Contains(src, "OriginSend(")
}

// RuleTL002 fires when the source uses IsUser() for authorization.
// Caller identity must be derived from the realm handle (the `cur realm`
// argument / IsUserCall), not from a bare IsUser() check.
func RuleTL002(src string) bool {
	return strings.Contains(src, "IsUser()")
}

// RuleTL003 fires when the source imports a realm path. Pure packages must
// stay stateless; realm state belongs in realms, never in packages.
func RuleTL003(src string) bool {
	return strings.Contains(src, `"gno.land/r/`)
}

// Check runs every rule over src and returns all findings, in rule order.
func Check(src string) []Finding {
	findings := []Finding{}
	if RuleTL001(src) {
		findings = append(findings, Finding{
			ID:       "TL-001",
			Severity: "High",
			Detail:   "OriginSend moves funds to the transaction origin",
		})
	}
	if RuleTL002(src) {
		findings = append(findings, Finding{
			ID:       "TL-002",
			Severity: "Medium",
			Detail:   "IsUser() used for authorization; use the realm handle instead",
		})
	}
	if RuleTL003(src) {
		findings = append(findings, Finding{
			ID:       "TL-003",
			Severity: "Medium",
			Detail:   "pure package imports a realm path (gno.land/r/...)",
		})
	}
	return findings
}

// Score derives a 0-100 score from findings: High -40, Medium -20,
// Low -5, floored at 0. A clean source scores 100.
func Score(findings []Finding) int {
	score := 100
	for _, f := range findings {
		if f.Severity == "High" {
			score -= weightHigh
		} else if f.Severity == "Medium" {
			score -= weightMedium
		} else if f.Severity == "Low" {
			score -= weightLow
		}
	}
	if score < 0 {
		score = 0
	}
	return score
}
