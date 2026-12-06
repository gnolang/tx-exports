// Package clauses is a deterministic, stateless Gno library for auditing
// legal/service agreement clauses on-chain, computing SHA-256 content digests,
// and classifying counterparty risk for escrow realms and AI agents.
package clauses

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

// RiskGrade classifies the overall contractual risk level of an agreement.
type RiskGrade string

const (
	GradeLow      RiskGrade = "LOW"
	GradeMedium   RiskGrade = "MEDIUM"
	GradeHigh     RiskGrade = "HIGH"
	GradeCritical RiskGrade = "CRITICAL"
)

// Rule defines a single deterministic legal-clause risk detector.
type Rule struct {
	Code        string
	Name        string
	Weight      int
	Severity    string
	Triggers    []string
	Remediation string
}

// Finding represents a matched high-risk clause pattern in the analyzed text.
type Finding struct {
	Code        string
	Name        string
	Severity    string
	Weight      int
	MatchedTerm string
	Remediation string
}

// RiskReport holds the deterministic on-chain audit result for a clause text.
type RiskReport struct {
	DigestSHA256 string
	Score        int
	Grade        RiskGrade
	WordCount    int
	Findings     []Finding
}

// Rulebook returns a fresh copy of the 10 deterministic clause-risk detectors.
// Returning a fresh slice preserves immutability for importing realms.
func Rulebook() []Rule {
	return []Rule{
		{
			Code:        "CL-01",
			Name:        "Uncapped Liability",
			Weight:      22,
			Severity:    "HIGH",
			Triggers:    []string{"unlimited liability", "uncapped liability", "without limitation of liability", "no cap on liability"},
			Remediation: "Cap aggregate liability at 1x total fees paid under the agreement.",
		},
		{
			Code:        "CL-02",
			Name:        "Unilateral Termination Without Notice",
			Weight:      16,
			Severity:    "HIGH",
			Triggers:    []string{"terminate at any time without notice", "termination without notice", "terminate immediately without cause", "sole discretion without notice"},
			Remediation: "Require at least 14 days written notice and payment for delivered milestones.",
		},
		{
			Code:        "CL-03",
			Name:        "Unconditional IP Assignment Before Payment",
			Weight:      18,
			Severity:    "HIGH",
			Triggers:    []string{"irrevocably assigns all intellectual property", "all ip transfers immediately", "work made for hire regardless of payment", "waives all moral rights"},
			Remediation: "Condition IP transfer explicitly upon full release of escrowed payment.",
		},
		{
			Code:        "CL-04",
			Name:        "Automatic Renewal Lock-In",
			Weight:      12,
			Severity:    "MEDIUM",
			Triggers:    []string{"automatically renew", "auto-renew", "evergreen renewal", "automatically extends for successive"},
			Remediation: "Replace auto-renewal with mutual written opt-in renewal.",
		},
		{
			Code:        "CL-05",
			Name:        "Asymmetric Indemnification",
			Weight:      15,
			Severity:    "HIGH",
			Triggers:    []string{"indemnify and hold harmless for any and all claims", "solely indemnify", "defend and indemnify against all third-party claims without cap"},
			Remediation: "Make indemnification mutual and limited to gross negligence or IP infringement.",
		},
		{
			Code:        "CL-06",
			Name:        "Non-Compete Overreach",
			Weight:      14,
			Severity:    "MEDIUM",
			Triggers:    []string{"worldwide non-compete", "shall not work with any competitor", "non-competition for 24 months", "non-competition for 36 months", "restrictive non-compete"},
			Remediation: "Limit restrictions to direct confidentiality and named client non-solicitation.",
		},
		{
			Code:        "CL-07",
			Name:        "Excessive Payment Delay (Net-90+)",
			Weight:      12,
			Severity:    "MEDIUM",
			Triggers:    []string{"net 90", "net-90", "net 120", "net-120", "within 90 days", "within 120 days"},
			Remediation: "Use on-chain milestone escrow release within 7 days of deliverable approval.",
		},
		{
			Code:        "CL-08",
			Name:        "Unilateral Scope Change",
			Weight:      12,
			Severity:    "MEDIUM",
			Triggers:    []string{"modify scope at its sole discretion", "unilateral change order", "additional work at no extra cost", "unlimited revisions"},
			Remediation: "Require bilateral written change orders with explicit fee adjustments.",
		},
		{
			Code:        "CL-09",
			Name:        "Hidden Liquidated Damages / Penalty",
			Weight:      14,
			Severity:    "HIGH",
			Triggers:    []string{"liquidated damages of", "forfeit all fees", "penalty of 100%", "non-refundable penalty"},
			Remediation: "Remove punitive forfeitures; tie remedies to verifiable milestone delivery.",
		},
		{
			Code:        "CL-10",
			Name:        "Mandatory Foreign Arbitration / Class Waiver",
			Weight:      10,
			Severity:    "MEDIUM",
			Triggers:    []string{"waives right to jury", "binding arbitration in", "waives any right to dispute", "exclusive jurisdiction without appeal"},
			Remediation: "Designate a neutral on-chain escrow arbiter for fast milestone dispute settlement.",
		},
	}
}

// Fingerprint returns the lowercase hex-encoded SHA-256 digest of normalized text.
func Fingerprint(text string) string {
	normalized := strings.TrimSpace(text)
	sum := sha256.Sum256([]byte(normalized))
	return hex.EncodeToString(sum[:])
}

// AnalyzeClause deterministically evaluates a contract or milestone clause text
// and returns a bounded 0-100 risk score, risk grade, SHA-256 digest, and findings.
func AnalyzeClause(text string) RiskReport {
	trimmed := strings.TrimSpace(text)
	lower := strings.ToLower(trimmed)

	words := strings.Fields(trimmed)
	rules := Rulebook()

	var findings []Finding
	score := 0

	for _, rule := range rules {
		for _, trig := range rule.Triggers {
			if strings.Contains(lower, trig) {
				findings = append(findings, Finding{
					Code:        rule.Code,
					Name:        rule.Name,
					Severity:    rule.Severity,
					Weight:      rule.Weight,
					MatchedTerm: trig,
					Remediation: rule.Remediation,
				})
				score += rule.Weight
				break
			}
		}
	}

	if score > 100 {
		score = 100
	}

	return RiskReport{
		DigestSHA256: Fingerprint(trimmed),
		Score:        score,
		Grade:        GradeForScore(score),
		WordCount:    len(words),
		Findings:     findings,
	}
}

// GradeForScore maps a 0-100 risk score to a RiskGrade.
func GradeForScore(score int) RiskGrade {
	switch {
	case score >= 60:
		return GradeCritical
	case score >= 35:
		return GradeHigh
	case score >= 15:
		return GradeMedium
	default:
		return GradeLow
	}
}

// EscapeJSON escapes control characters and quotes for deterministic JSON output.
func EscapeJSON(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(`\u00`)
				const hexdigits = "0123456789abcdef"
				b.WriteByte(hexdigits[c>>4])
				b.WriteByte(hexdigits[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}

// ReportToJSON serializes a RiskReport into deterministic JSON for AI agents and RPC clients.
func ReportToJSON(r RiskReport) string {
	var b strings.Builder
	b.WriteString(`{"digest_sha256":"`)
	b.WriteString(EscapeJSON(r.DigestSHA256))
	b.WriteString(`","score":`)
	b.WriteString(strconv.Itoa(r.Score))
	b.WriteString(`,"grade":"`)
	b.WriteString(string(r.Grade))
	b.WriteString(`","word_count":`)
	b.WriteString(strconv.Itoa(r.WordCount))
	b.WriteString(`,"findings":[`)
	for i, f := range r.Findings {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"code":"`)
		b.WriteString(EscapeJSON(f.Code))
		b.WriteString(`","name":"`)
		b.WriteString(EscapeJSON(f.Name))
		b.WriteString(`","severity":"`)
		b.WriteString(EscapeJSON(f.Severity))
		b.WriteString(`","weight":`)
		b.WriteString(strconv.Itoa(f.Weight))
		b.WriteString(`,"matched_term":"`)
		b.WriteString(EscapeJSON(f.MatchedTerm))
		b.WriteString(`","remediation":"`)
		b.WriteString(EscapeJSON(f.Remediation))
		b.WriteString(`"}`)
	}
	b.WriteString(`]}`)
	return b.String()
}
