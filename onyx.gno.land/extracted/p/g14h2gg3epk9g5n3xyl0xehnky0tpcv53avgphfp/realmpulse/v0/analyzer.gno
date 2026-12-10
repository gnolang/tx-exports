// Package realmpulse provides a deterministic, pure-Gno static security analyzer
// for Gno Interrealm-v2 realms and gnoweb Render() surfaces, plus on-chain SVG
// security shield rendering.
package realmpulse

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
)

// Severity levels for static security findings.
const (
	SeverityCritical = "CRITICAL"
	SeverityHigh     = "HIGH"
	SeverityMedium   = "MEDIUM"
	SeverityLow      = "LOW"
)

// Finding describes a single deterministic Interrealm-v2 or gnoweb security check result.
type Finding struct {
	RuleID      string
	Severity    string
	Penalty     int
	Title       string
	Taxonomy    string
	Remediation string
}

// RuleSpec documents one static rule in the RealmPulse catalog.
type RuleSpec struct {
	RuleID      string
	Severity    string
	Penalty     int
	Title       string
	Taxonomy    string
	Remediation string
}

// Report is the immutable, deterministic result of analyzing a Gno realm source payload.
type Report struct {
	SourceSHA256  string
	SourceBytes   int
	LineCount     int
	Score         int
	Grade         string
	CriticalCount int
	HighCount     int
	MediumCount   int
	LowCount      int
	Findings      []Finding
}

// Catalog returns all 10 deterministic rules enforced by AnalyzeSource.
func Catalog() []RuleSpec {
	return []RuleSpec{
		{
			RuleID:      "RP01",
			Severity:    SeverityCritical,
			Penalty:     30,
			Title:       "OriginSend() without IsUserCall() guard",
			Taxonomy:    "Payment Guard (Interrealm v2)",
			Remediation: "Guard OriginSend() with cur.Previous().IsUserCall(); never rely on IsUser() alone because MsgRun ephemerals can consume OriginSend.",
		},
		{
			RuleID:      "RP02",
			Severity:    SeverityCritical,
			Penalty:     25,
			Title:       "unsafe.PreviousRealm() stack-walker auth hazard",
			Taxonomy:    "Class 2: Designation Forgery",
			Remediation: "Use a crossing function func F(cur realm, ...) and derive caller identity from cur.Previous().Address() instead of unsafe.PreviousRealm().",
		},
		{
			RuleID:      "RP03",
			Severity:    SeverityHigh,
			Penalty:     20,
			Title:       "cur realm capability mutation or address-of hazard",
			Taxonomy:    "Class 1a/1b: cur-Disclosure & Fixed Binding",
			Remediation: "Never reassign cur, take &cur, or forward bare cur into untrusted external packages; invoke external crossing functions via cross(cur).",
		},
		{
			RuleID:      "RP04",
			Severity:    SeverityHigh,
			Penalty:     18,
			Title:       "OriginCaller() used inside crossing realm",
			Taxonomy:    "Class 2: Caller Identity Confusion",
			Remediation: "Use cur.Previous().Address() for direct caller checks inside crossing functions rather than unsafe.OriginCaller().",
		},
		{
			RuleID:      "RP05",
			Severity:    SeverityHigh,
			Penalty:     15,
			Title:       "Secondary realm parameter missing IsCurrent() check",
			Taxonomy:    "Class 2: Stale Realm Spoofing",
			Remediation: "Validate every secondary/helper realm parameter with if !rlm.IsCurrent() { panic(...) } before reading authority or Address().",
		},
		{
			RuleID:      "RP06",
			Severity:    SeverityMedium,
			Penalty:     12,
			Title:       "Render() surface missing markdown sanitization",
			Taxonomy:    "gnoweb Markdown Injection",
			Remediation: "Import gno.land/p/nt/markdown/sanitize/v0 (or chain/markdown) and escape path and user-controlled strings before emitting Render() output.",
		},
		{
			RuleID:      "RP07",
			Severity:    SeverityMedium,
			Penalty:     10,
			Title:       "Raw HTML or hidden form input in Render() output",
			Taxonomy:    "gnoweb Safe-Mode / Agent Prompt Safety",
			Remediation: "Avoid <script>, <iframe>, and hidden <input> tags; use gnoweb native <gno-form>, <gno-button>, <gno-frame>, and SVG data URIs.",
		},
		{
			RuleID:      "RP08",
			Severity:    SeverityMedium,
			Penalty:     10,
			Title:       "Unbounded map state instead of avl.Tree",
			Taxonomy:    "VM Storage & Render Determinism",
			Remediation: "Store growing keyed realm state in gno.land/p/nt/avl/v0 (or bptree/v0) to prevent full-map rewrites and guarantee deterministic ordering.",
		},
		{
			RuleID:      "RP09",
			Severity:    SeverityLow,
			Penalty:     8,
			Title:       "Deprecated pre-Onyx (std / pearl) import path",
			Taxonomy:    "Onyx v1.8 / gpao Auto-Approval Compatibility",
			Remediation: "Migrate std -> chain + chain/runtime and update version-at-leaf imports (e.g., gno.land/p/nt/avl/v0, p/nt/grc20/v0) so gpao activates the realm.",
		},
		{
			RuleID:      "RP10",
			Severity:    SeverityLow,
			Penalty:     6,
			Title:       "Crossing realm lacks chain.Emit() telemetry",
			Taxonomy:    "Observability & Indexer Readiness",
			Remediation: "Emit structured chain.Emit(...) events on key state transitions so off-chain indexers and wallets can verify execution receipts.",
		},
	}
}

// HashSource computes the lowercase hex SHA-256 digest of a Gno source string.
func HashSource(src string) string {
	sum := sha256.Sum256([]byte(src))
	return hex.EncodeToString(sum[:])
}

// StripComments removes // line comments and /* */ block comments while preserving
// quoted string literals and newlines, preventing false positives on docstrings.
func StripComments(src string) string {
	n := len(src)
	var b strings.Builder
	b.Grow(n)

	inLineComment := false
	inBlockComment := false
	inDoubleQuote := false
	inBacktick := false
	escaped := false

	for i := 0; i < n; i++ {
		c := src[i]

		if inLineComment {
			if c == '\n' {
				inLineComment = false
				b.WriteByte('\n')
			}
			continue
		}

		if inBlockComment {
			if c == '\n' {
				b.WriteByte('\n')
			}
			if c == '*' && i+1 < n && src[i+1] == '/' {
				inBlockComment = false
				i++
			}
			continue
		}

		if inDoubleQuote {
			b.WriteByte(c)
			if escaped {
				escaped = false
				continue
			}
			if c == '\\' {
				escaped = true
			} else if c == '"' {
				inDoubleQuote = false
			}
			continue
		}

		if inBacktick {
			b.WriteByte(c)
			if c == '`' {
				inBacktick = false
			}
			continue
		}

		if c == '/' && i+1 < n {
			next := src[i+1]
			if next == '/' {
				inLineComment = true
				i++
				continue
			}
			if next == '*' {
				inBlockComment = true
				i++
				continue
			}
		}

		if c == '"' {
			inDoubleQuote = true
			b.WriteByte(c)
			continue
		}
		if c == '`' {
			inBacktick = true
			b.WriteByte(c)
			continue
		}

		b.WriteByte(c)
	}
	return b.String()
}

// StripCodeStrings replaces string literals (after comments are stripped) with empty quotes
// so code-level checks do not fire on literal strings such as documentation text.
func StripCodeStrings(code string) string {
	n := len(code)
	var b strings.Builder
	b.Grow(n)

	inDoubleQuote := false
	inBacktick := false
	escaped := false

	for i := 0; i < n; i++ {
		c := code[i]
		if inDoubleQuote {
			if escaped {
				escaped = false
				continue
			}
			if c == '\\' {
				escaped = true
				continue
			}
			if c == '"' {
				inDoubleQuote = false
				b.WriteByte('"')
			}
			continue
		}
		if inBacktick {
			if c == '`' {
				inBacktick = false
				b.WriteByte('`')
			}
			continue
		}
		if c == '"' {
			inDoubleQuote = true
			b.WriteByte('"')
			continue
		}
		if c == '`' {
			inBacktick = true
			b.WriteByte('`')
			continue
		}
		b.WriteByte(c)
	}
	return b.String()
}

// GradeForScore maps a 0..100 numeric security score to an A+..F letter grade.
func GradeForScore(score int) string {
	switch {
	case score >= 95:
		return "A+"
	case score >= 85:
		return "A"
	case score >= 75:
		return "B"
	case score >= 60:
		return "C"
	case score >= 40:
		return "D"
	default:
		return "F"
	}
}

func hasSecondaryRealmParam(codeNoStr string) bool {
	lines := strings.Split(codeNoStr, "\n")
	for _, line := range lines {
		trim := strings.TrimSpace(line)
		if !strings.HasPrefix(trim, "func ") {
			continue
		}
		openIdx := strings.Index(trim, "(")
		if openIdx < 0 {
			continue
		}
		// Skip method receiver func (r *T) Name(...)
		if strings.HasPrefix(trim, "func (") {
			closeRec := strings.Index(trim[openIdx:], ")")
			if closeRec < 0 {
				continue
			}
			rest := trim[openIdx+closeRec+1:]
			nextOpen := strings.Index(rest, "(")
			if nextOpen < 0 {
				continue
			}
			trim = rest[nextOpen:]
		} else {
			trim = trim[openIdx:]
		}
		closeIdx := strings.Index(trim, ")")
		if closeIdx < 0 {
			continue
		}
		params := strings.Split(trim[1:closeIdx], ",")
		for i := 1; i < len(params); i++ {
			fields := strings.Fields(params[i])
			for _, f := range fields {
				if f == "realm" {
					return true
				}
			}
		}
	}
	return false
}

func hasDeprecatedImports(code string) bool {
	return strings.Contains(code, "\"std\"") ||
		strings.Contains(code, "\"gno.land/p/demo/") ||
		strings.Contains(code, "/v0/rotree\"") ||
		strings.Contains(code, "/v0/exts/")
}

func hasUnsafeRawHTML(code string) bool {
	lower := strings.ToLower(code)
	return strings.Contains(lower, "<script") ||
		strings.Contains(lower, "<iframe") ||
		strings.Contains(lower, "type=\"hidden\"") ||
		strings.Contains(lower, "type='hidden'")
}

func hasCrossingFunc(codeNoStr string) bool {
	return strings.Contains(codeNoStr, "(cur realm")
}

// AnalyzeSource executes all 10 deterministic Interrealm-v2 & gnoweb rules on Gno source code.
func AnalyzeSource(src string) Report {
	cleanWithStrings := StripComments(src)
	code := StripCodeStrings(cleanWithStrings)
	specs := Catalog()

	rep := Report{
		SourceSHA256: HashSource(src),
		SourceBytes:  len(src),
		LineCount:    strings.Count(src, "\n") + 1,
		Score:        100,
	}

	addFinding := func(idx int) {
		s := specs[idx]
		rep.Findings = append(rep.Findings, Finding{
			RuleID:      s.RuleID,
			Severity:    s.Severity,
			Penalty:     s.Penalty,
			Title:       s.Title,
			Taxonomy:    s.Taxonomy,
			Remediation: s.Remediation,
		})
		rep.Score -= s.Penalty
		switch s.Severity {
		case SeverityCritical:
			rep.CriticalCount++
		case SeverityHigh:
			rep.HighCount++
		case SeverityMedium:
			rep.MediumCount++
		case SeverityLow:
			rep.LowCount++
		}
	}

	// RP01: OriginSend() without IsUserCall() guard.
	if strings.Contains(code, "OriginSend(") && !strings.Contains(code, ".IsUserCall()") {
		addFinding(0)
	}

	// RP02: unsafe.PreviousRealm() used in source.
	if strings.Contains(code, "unsafe.PreviousRealm(") {
		addFinding(1)
	}

	// RP03: cur reassignment or &cur address-of violation.
	if strings.Contains(code, "cur = ") ||
		strings.Contains(code, "cur=") ||
		strings.Contains(code, "&cur") {
		addFinding(2)
	}

	// RP04: OriginCaller() used inside a crossing realm.
	if hasCrossingFunc(code) && strings.Contains(code, "OriginCaller(") {
		addFinding(3)
	}

	// RP05: Secondary realm parameter missing IsCurrent() check.
	if hasSecondaryRealmParam(code) && !strings.Contains(code, ".IsCurrent()") {
		addFinding(4)
	}

	// RP06: Render(path string) defined without markdown sanitizer.
	if strings.Contains(code, "func Render(") &&
		!strings.Contains(cleanWithStrings, "markdown/sanitize") &&
		!strings.Contains(cleanWithStrings, "chain/markdown") {
		addFinding(5)
	}

	// RP07: Raw HTML / hidden input tags in Render() code.
	if strings.Contains(code, "func Render(") && hasUnsafeRawHTML(cleanWithStrings) {
		addFinding(6)
	}

	// RP08: Unbounded Go map state declared in realm without avl/bptree.
	if strings.Contains(code, "map[") &&
		!strings.Contains(cleanWithStrings, "p/nt/avl") &&
		!strings.Contains(cleanWithStrings, "p/nt/bptree") {
		addFinding(7)
	}

	// RP09: Deprecated pre-Onyx (std / pearl) import path.
	if hasDeprecatedImports(cleanWithStrings) {
		addFinding(8)
	}

	// RP10: Crossing realm without chain.Emit() events.
	if hasCrossingFunc(code) && !strings.Contains(code, "chain.Emit(") {
		addFinding(9)
	}

	if rep.Score < 0 {
		rep.Score = 0
	}
	rep.Grade = GradeForScore(rep.Score)
	return rep
}
