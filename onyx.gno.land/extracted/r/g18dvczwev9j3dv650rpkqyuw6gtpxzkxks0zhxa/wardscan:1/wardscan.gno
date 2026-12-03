// Package wardscan implements an on-chain security audit attestation registry
// and CSP-compatible dynamic SVG badge renderer for Gno.land realms.
package wardscan

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g18dvczwev9j3dv650rpkqyuw6gtpxzkxks0zhxa/wardguard"
)

const (
	maxPkgPathLen     = 160
	maxSummaryLen     = 512
	maxRulesVerLen    = 32
	maxReasonLen      = 280
	maxDisputesPerRep = 50
	realmRoutePrefix  = "/r/g18dvczwev9j3dv650rpkqyuw6gtpxzkxks0zhxa/wardscan"
	benchRoutePrefix  = "/r/g18dvczwev9j3dv650rpkqyuw6gtpxzkxks0zhxa/wardbench"
)

// AuditReport is an immutable on-chain security attestation bound to a target
// package path and its canonical source SHA-256 hash.
type AuditReport struct {
	ID            uint64
	TargetPkgPath string
	SourceSHA256  string
	Auditor       address
	BlockHeight   int64
	Timestamp     int64
	Score         int
	Grade         string
	Critical      int
	High          int
	Medium        int
	Low           int
	Summary       string
	RulesVersion  string
	DisputeCount  int
}

// Dispute records a community challenge against a submitted audit report.
type Dispute struct {
	Reporter    address
	BlockHeight int64
	Timestamp   int64
	Reason      string
}

var (
	nextReportID uint64
	reports      []*AuditReport
	pkgOrder     []string
	latestByPkg  = make(map[string]uint64)
	historyByPkg = make(map[string][]uint64)
	disputesByID = make(map[uint64][]*Dispute)
)

// GradeForScore maps a 0..100 security score to a letter grade.
func GradeForScore(score int) string {
	switch {
	case score >= 95:
		return "A+"
	case score >= 85:
		return "A"
	case score >= 70:
		return "B"
	case score >= 50:
		return "C"
	default:
		return "F"
	}
}

// SubmitReport records an immutable on-chain audit attestation for targetPkgPath
// bound to sourceSHA256, returning the newly assigned report ID.
func SubmitReport(
	cur realm,
	targetPkgPath string,
	sourceSHA256 string,
	score int,
	criticalCount int,
	highCount int,
	mediumCount int,
	lowCount int,
	summary string,
	rulesVersion string,
) uint64 {
	prev := cur.Previous()
	wardguard.AssertOriginCall(prev)

	pkg := strings.TrimSpace(targetPkgPath)
	hash := strings.ToLower(strings.TrimSpace(sourceSHA256))
	sum := strings.TrimSpace(summary)
	ver := strings.TrimSpace(rulesVersion)

	wardguard.CheckMaxLen(pkg, maxPkgPathLen)
	wardguard.CheckMaxLen(sum, maxSummaryLen)
	wardguard.CheckMaxLen(ver, maxRulesVerLen)
	if !strings.HasPrefix(pkg, "gno.land/") || len(pkg) < 12 {
		panic("wardscan: targetPkgPath must start with gno.land/")
	}
	if !isValidSHA256Hex(hash) {
		panic("wardscan: sourceSHA256 must be 64 lowercase hex characters")
	}
	if ver == "" {
		ver = "v1.0.0"
	}

	wardguard.CheckRange(int64(score), 0, 100)
	wardguard.CheckRange(int64(criticalCount), 0, 1000)
	wardguard.CheckRange(int64(highCount), 0, 1000)
	wardguard.CheckRange(int64(mediumCount), 0, 1000)
	wardguard.CheckRange(int64(lowCount), 0, 1000)

	nextReportID++
	id := nextReportID
	grade := GradeForScore(score)
	height := runtime.ChainHeight()
	now := time.Now().Unix()
	auditor := prev.Address()

	rep := &AuditReport{
		ID:            id,
		TargetPkgPath: pkg,
		SourceSHA256:  hash,
		Auditor:       auditor,
		BlockHeight:   height,
		Timestamp:     now,
		Score:         score,
		Grade:         grade,
		Critical:      criticalCount,
		High:          highCount,
		Medium:        mediumCount,
		Low:           lowCount,
		Summary:       sum,
		RulesVersion:  ver,
	}

	reports = append(reports, rep)
	if _, exists := latestByPkg[pkg]; !exists {
		pkgOrder = append(pkgOrder, pkg)
	}
	latestByPkg[pkg] = id
	historyByPkg[pkg] = append(historyByPkg[pkg], id)

	chain.Emit(
		"WardScanReportSubmitted",
		"report_id", strconv.FormatUint(id, 10),
		"target", pkg,
		"sha256", hash,
		"score", strconv.Itoa(score),
		"grade", grade,
		"auditor", auditor.String(),
	)
	return id
}

// DisputeReport attaches a bounded community dispute note to an existing report.
func DisputeReport(cur realm, reportID uint64, reason string) {
	prev := cur.Previous()
	wardguard.AssertOriginCall(prev)

	rep := findReport(reportID)
	if rep == nil {
		panic("wardscan: report not found")
	}
	cleanReason := strings.TrimSpace(reason)
	if cleanReason == "" {
		panic("wardscan: dispute reason must not be empty")
	}
	wardguard.CheckMaxLen(cleanReason, maxReasonLen)

	existing := disputesByID[reportID]
	if len(existing) >= maxDisputesPerRep {
		panic("wardscan: dispute limit reached for report")
	}

	reporter := prev.Address()
	d := &Dispute{
		Reporter:    reporter,
		BlockHeight: runtime.ChainHeight(),
		Timestamp:   time.Now().Unix(),
		Reason:      cleanReason,
	}
	disputesByID[reportID] = append(existing, d)
	rep.DisputeCount++

	chain.Emit(
		"WardScanReportDisputed",
		"report_id", strconv.FormatUint(reportID, 10),
		"reporter", reporter.String(),
	)
}

// VerifySourceHash returns true if the latest attestation for targetPkgPath
// matches the supplied 64-char hex sourceSHA256 digest.
func VerifySourceHash(targetPkgPath, sourceSHA256 string) bool {
	pkg := strings.TrimSpace(targetPkgPath)
	hash := strings.ToLower(strings.TrimSpace(sourceSHA256))
	id, ok := latestByPkg[pkg]
	if !ok {
		return false
	}
	rep := findReport(id)
	if rep == nil {
		return false
	}
	return rep.SourceSHA256 == hash
}

// GetLatestReport returns a compact JSON representation of the latest audit
// report for targetPkgPath, or an empty string if none exists.
func GetLatestReport(targetPkgPath string) string {
	pkg := strings.TrimSpace(targetPkgPath)
	id, ok := latestByPkg[pkg]
	if !ok {
		return ""
	}
	rep := findReport(id)
	if rep == nil {
		return ""
	}
	var b strings.Builder
	b.WriteString(`{"id":`)
	b.WriteString(strconv.FormatUint(rep.ID, 10))
	b.WriteString(`,"target":"`)
	b.WriteString(escapeJSON(rep.TargetPkgPath))
	b.WriteString(`","sha256":"`)
	b.WriteString(rep.SourceSHA256)
	b.WriteString(`","score":`)
	b.WriteString(strconv.Itoa(rep.Score))
	b.WriteString(`,"grade":"`)
	b.WriteString(rep.Grade)
	b.WriteString(`","critical":`)
	b.WriteString(strconv.Itoa(rep.Critical))
	b.WriteString(`,"high":`)
	b.WriteString(strconv.Itoa(rep.High))
	b.WriteString(`,"medium":`)
	b.WriteString(strconv.Itoa(rep.Medium))
	b.WriteString(`,"low":`)
	b.WriteString(strconv.Itoa(rep.Low))
	b.WriteString(`,"disputes":`)
	b.WriteString(strconv.Itoa(rep.DisputeCount))
	b.WriteString(`,"block_height":`)
	b.WriteString(strconv.FormatInt(rep.BlockHeight, 10))
	b.WriteString(`,"auditor":"`)
	b.WriteString(rep.Auditor.String())
	b.WriteString(`","rules_version":"`)
	b.WriteString(escapeJSON(rep.RulesVersion))
	b.WriteString(`"}`)
	return b.String()
}

// ReportCount returns the total number of audit attestations stored on-chain.
func ReportCount() uint64 {
	return nextReportID
}

// Render serves the native gnoweb dashboard, per-report detail pages, and
// package audit histories with full wardguard sanitization.
func Render(path string) string {
	cleanPath := strings.TrimPrefix(strings.TrimSpace(path), "/")
	if cleanPath == "" {
		return renderHome()
	}
	if strings.HasPrefix(cleanPath, "report/") {
		idStr := strings.TrimPrefix(cleanPath, "report/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return renderNotFound(cleanPath)
		}
		rep := findReport(id)
		if rep == nil {
			return renderNotFound(cleanPath)
		}
		return renderReportDetail(rep)
	}
	if strings.HasPrefix(cleanPath, "pkg/") {
		pkg := strings.TrimPrefix(cleanPath, "pkg/")
		if _, ok := latestByPkg[pkg]; ok {
			return renderPackageHistory(pkg)
		}
		return renderNotFound(cleanPath)
	}
	return renderNotFound(cleanPath)
}

func renderHome() string {
	var b strings.Builder

	totalAttestations := len(reports)
	totalPkgs := len(pkgOrder)
	verifiedCount := 0
	totalCriticals := 0
	totalDisputes := 0

	for _, pkg := range pkgOrder {
		rep := findReport(latestByPkg[pkg])
		if rep == nil {
			continue
		}
		if rep.Score >= 85 && rep.Critical == 0 {
			verifiedCount++
		}
		totalCriticals += rep.Critical
		totalDisputes += rep.DisputeCount
	}

	b.WriteString("# WardScan — On-Chain Security Audit Registry\n\n")
	b.WriteString("![WardScan Registry](")
	b.WriteString(buildHeaderBadgeURI(totalPkgs, verifiedCount))
	b.WriteString(")\n\n")
	b.WriteString("Deterministic Gno 1.0 AST security attestations bound to canonical source **SHA-256** fingerprints. ")
	b.WriteString("All user inputs are sanitized through `wardguard` with zero `chain/runtime/unsafe` dependencies.\n\n")

	b.WriteString("## Global Security Metrics\n\n")
	b.WriteString("| Attestations | Audited Packages | Grade A / A+ | Active Criticals | Community Disputes |\n")
	b.WriteString("| --- | --- | --- | --- | --- |\n")
	b.WriteString("| **")
	b.WriteString(strconv.Itoa(totalAttestations))
	b.WriteString("** | **")
	b.WriteString(strconv.Itoa(totalPkgs))
	b.WriteString("** | **")
	b.WriteString(strconv.Itoa(verifiedCount))
	b.WriteString("** | **")
	b.WriteString(strconv.Itoa(totalCriticals))
	b.WriteString("** | **")
	b.WriteString(strconv.Itoa(totalDisputes))
	b.WriteString("** |\n\n")

	b.WriteString("## Audited Realms Leaderboard\n\n")
	if totalPkgs == 0 {
		b.WriteString("_No audit reports have been submitted yet. Run `wardscan scan` and invoke `SubmitReport` to publish the first attestation._\n\n")
	} else {
		b.WriteString("| Report | Target Realm | Badge | Findings (C/H/M/L) | Source SHA-256 | Block | Status |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")
		for _, pkg := range pkgOrder {
			rep := findReport(latestByPkg[pkg])
			if rep == nil {
				continue
			}
			idStr := strconv.FormatUint(rep.ID, 10)
			safePkg := wardguard.SanitizeTableCell(rep.TargetPkgPath)
			shortHash := rep.SourceSHA256
			if len(shortHash) > 12 {
				shortHash = shortHash[:12] + "..."
			}
			status := "Verified"
			if rep.DisputeCount > 0 {
				status = "Disputed (" + strconv.Itoa(rep.DisputeCount) + ")"
			} else if rep.Critical > 0 {
				status = "Critical Risk"
			}

			b.WriteString("| [#")
			b.WriteString(idStr)
			b.WriteString("](")
			b.WriteString(realmRoutePrefix)
			b.WriteString(":report/")
			b.WriteString(idStr)
			b.WriteString(") | `")
			b.WriteString(safePkg)
			b.WriteString("` | ![")
			b.WriteString(wardguard.EscapeSVGText(rep.Grade))
			b.WriteString("](")
			b.WriteString(buildGradeBadgeURI(rep.Grade, rep.Score))
			b.WriteString(") | ")
			b.WriteString(strconv.Itoa(rep.Critical))
			b.WriteString(" / ")
			b.WriteString(strconv.Itoa(rep.High))
			b.WriteString(" / ")
			b.WriteString(strconv.Itoa(rep.Medium))
			b.WriteString(" / ")
			b.WriteString(strconv.Itoa(rep.Low))
			b.WriteString(" | `")
			b.WriteString(wardguard.SanitizeTableCell(shortHash))
			b.WriteString("` | ")
			b.WriteString(strconv.FormatInt(rep.BlockHeight, 10))
			b.WriteString(" | ")
			b.WriteString(wardguard.SanitizeTableCell(status))
			b.WriteString(" |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Live Vulnerable Benchmark Realms (`wardbench`)\n\n")
	b.WriteString("Inspect four intentionally vulnerable Gno 1.0 realms deployed on Onyx testnet to verify deterministic detection end-to-end:\n\n")
	b.WriteString("- [wardbench/impersonate](")
	b.WriteString(benchRoutePrefix)
	b.WriteString("/impersonate) — Class 1a/1b `cur` leak & Class 2 explicit caller spoofing (`WS-002`, `WS-003`)\n")
	b.WriteString("- [wardbench/unsafe_escape](")
	b.WriteString(benchRoutePrefix)
	b.WriteString("/unsafe_escape) — `chain/runtime/unsafe` bypass & unguarded `SendCoins` (`WS-001`, `WS-004`, `WS-008`)\n")
	b.WriteString("- [wardbench/render_xss](")
	b.WriteString(benchRoutePrefix)
	b.WriteString("/render_xss) — Unsanitized `Render(path)` Markdown/HTML injection (`WS-007`, `WS-010`)\n")
	b.WriteString("- [wardbench/open_iface](")
	b.WriteString(benchRoutePrefix)
	b.WriteString("/open_iface) — Class 3/4 open interface injection, missing `cur realm` crossing & unbounded state (`WS-005`, `WS-006`, `WS-009`)\n")
	return b.String()
}

func renderReportDetail(rep *AuditReport) string {
	var b strings.Builder
	idStr := strconv.FormatUint(rep.ID, 10)
	safePkg := wardguard.SanitizeMarkdown(rep.TargetPkgPath)
	badgeURI := buildGradeBadgeURI(rep.Grade, rep.Score)
	chartURI := buildRiskChartURI(rep.Critical, rep.High, rep.Medium, rep.Low)

	b.WriteString("[&larr; Back to WardScan Registry](")
	b.WriteString(realmRoutePrefix)
	b.WriteString(")\n\n")

	b.WriteString("# Audit Report #")
	b.WriteString(idStr)
	b.WriteString(" — `")
	b.WriteString(safePkg)
	b.WriteString("`\n\n")

	b.WriteString("![WardScan Grade](")
	b.WriteString(badgeURI)
	b.WriteString(")\n\n")

	b.WriteString("![Risk Breakdown](")
	b.WriteString(chartURI)
	b.WriteString(")\n\n")

	b.WriteString("## Attestation Metadata\n\n")
	b.WriteString("| Field | Value |\n")
	b.WriteString("| --- | --- |\n")
	b.WriteString("| Report ID | `#")
	b.WriteString(idStr)
	b.WriteString("` |\n")
	b.WriteString("| Target Package | `")
	b.WriteString(wardguard.SanitizeTableCell(rep.TargetPkgPath))
	b.WriteString("` |\n")
	b.WriteString("| Source SHA-256 | `")
	b.WriteString(wardguard.SanitizeTableCell(rep.SourceSHA256))
	b.WriteString("` |\n")
	b.WriteString("| Score / Grade | **")
	b.WriteString(strconv.Itoa(rep.Score))
	b.WriteString("/100 (")
	b.WriteString(wardguard.SanitizeTableCell(rep.Grade))
	b.WriteString(")** |\n")
	b.WriteString("| Findings | Critical: ")
	b.WriteString(strconv.Itoa(rep.Critical))
	b.WriteString(", High: ")
	b.WriteString(strconv.Itoa(rep.High))
	b.WriteString(", Medium: ")
	b.WriteString(strconv.Itoa(rep.Medium))
	b.WriteString(", Low: ")
	b.WriteString(strconv.Itoa(rep.Low))
	b.WriteString(" |\n")
	b.WriteString("| Auditor | `")
	b.WriteString(rep.Auditor.String())
	b.WriteString("` |\n")
	b.WriteString("| Block Height | ")
	b.WriteString(strconv.FormatInt(rep.BlockHeight, 10))
	b.WriteString(" |\n")
	b.WriteString("| Unix Timestamp | ")
	b.WriteString(strconv.FormatInt(rep.Timestamp, 10))
	b.WriteString(" |\n")
	b.WriteString("| Ruleset Version | `")
	b.WriteString(wardguard.SanitizeTableCell(rep.RulesVersion))
	b.WriteString("` |\n")
	b.WriteString("| Summary | ")
	b.WriteString(wardguard.SanitizeTableCell(rep.Summary))
	b.WriteString(" |\n\n")

	// Multi-version audit history for this package
	hist := historyByPkg[rep.TargetPkgPath]
	if len(hist) > 0 {
		b.WriteString("## Package Audit History\n\n")
		b.WriteString("| Report | Score | Grade | Block | SHA-256 Prefix |\n")
		b.WriteString("| --- | --- | --- | --- | --- |\n")
		for i := len(hist) - 1; i >= 0; i-- {
			hr := findReport(hist[i])
			if hr == nil {
				continue
			}
			hID := strconv.FormatUint(hr.ID, 10)
			b.WriteString("| [#")
			b.WriteString(hID)
			b.WriteString("](")
			b.WriteString(realmRoutePrefix)
			b.WriteString(":report/")
			b.WriteString(hID)
			b.WriteString(") | ")
			b.WriteString(strconv.Itoa(hr.Score))
			b.WriteString("/100 | ")
			b.WriteString(wardguard.SanitizeTableCell(hr.Grade))
			b.WriteString(" | ")
			b.WriteString(strconv.FormatInt(hr.BlockHeight, 10))
			b.WriteString(" | `")
			b.WriteString(hr.SourceSHA256[:16])
			b.WriteString("...` |\n")
		}
		b.WriteString("\n")
	}

	// Disputes section
	b.WriteString("## Community Disputes (")
	b.WriteString(strconv.Itoa(rep.DisputeCount))
	b.WriteString(")\n\n")
	ds := disputesByID[rep.ID]
	if len(ds) == 0 {
		b.WriteString("_No disputes filed against this attestation._\n\n")
	} else {
		b.WriteString("| # | Reporter | Block | Reason |\n")
		b.WriteString("| --- | --- | --- | --- |\n")
		for idx, d := range ds {
			b.WriteString("| ")
			b.WriteString(strconv.Itoa(idx + 1))
			b.WriteString(" | `")
			b.WriteString(d.Reporter.String())
			b.WriteString("` | ")
			b.WriteString(strconv.FormatInt(d.BlockHeight, 10))
			b.WriteString(" | ")
			b.WriteString(wardguard.SanitizeTableCell(d.Reason))
			b.WriteString(" |\n")
		}
		b.WriteString("\n")
	}

	// Embeddable Markdown badge snippet
	b.WriteString("## Embeddable Markdown Badge\n\n")
	b.WriteString("Paste into any Gno realm `Render()` or `README.md`:\n\n")
	b.WriteString("```markdown\n[![WardScan ")
	b.WriteString(rep.Grade)
	b.WriteString("](")
	b.WriteString(badgeURI)
	b.WriteString(")](")
	b.WriteString(realmRoutePrefix)
	b.WriteString(":report/")
	b.WriteString(idStr)
	b.WriteString(")\n```\n")
	return b.String()
}

func renderPackageHistory(pkg string) string {
	id := latestByPkg[pkg]
	rep := findReport(id)
	if rep == nil {
		return renderNotFound("pkg/" + pkg)
	}
	return renderReportDetail(rep)
}

func renderNotFound(path string) string {
	safe := wardguard.SanitizeMarkdown(path)
	return "# 404 — Report Not Found\n\nRequested path `" + safe + "` does not match any attested report.\n\n[&larr; Return to WardScan Registry](" + realmRoutePrefix + ")\n"
}

func findReport(id uint64) *AuditReport {
	if id == 0 || id > uint64(len(reports)) {
		return nil
	}
	return reports[id-1]
}

func isValidSHA256Hex(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isDigit := c >= '0' && c <= '9'
		isHex := c >= 'a' && c <= 'f'
		if !isDigit && !isHex {
			return false
		}
	}
	return true
}

func escapeJSON(s string) string {
	var b strings.Builder
	b.Grow(len(s))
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
				continue
			}
			b.WriteByte(c)
		}
	}
	return b.String()
}
