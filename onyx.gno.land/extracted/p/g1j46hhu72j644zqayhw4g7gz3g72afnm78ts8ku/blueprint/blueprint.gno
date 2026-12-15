package blueprint

import (
	"encoding/base64"
	"errors"
	"strconv"
	"strings"
)

// Receipt status constants shared across RealmWorkbench realms.
const (
	StatusPending  = "pending"
	StatusVerified = "verified"
	StatusInert    = "inert"
	StatusFailed   = "failed"
)

// Blueprint describes a reusable Onyx-compatible Gno starter template.
type Blueprint struct {
	Slug        string
	Title       string
	Category    string
	Summary     string
	PkgPath     string
	Author      address
	CreatedAt   int64
	UsageCount  int
	VerifiedRef string
}

// DeploymentReceipt records an on-chain verification and deployment attestation.
type DeploymentReceipt struct {
	ID          int
	Slug        string
	RealmPath   string
	TxHash      string
	Status      string
	TestsPassed int
	TestsTotal  int
	Deployer    address
	BlockHeight int64
}

// StatsSummary aggregates catalog and deployment verification metrics.
type StatsSummary struct {
	TotalBlueprints  int
	TotalReceipts    int
	VerifiedReceipts int
	InertReceipts    int
}

// ValidateSlug checks that a blueprint slug is safe, URL-friendly, and compliant
// with hackathon branding rules (must not start with the "gno" prefix).
func ValidateSlug(slug string) error {
	if len(slug) < 3 || len(slug) > 48 {
		return errors.New("slug must be between 3 and 48 characters")
	}
	lower := strings.ToLower(slug)
	if strings.HasPrefix(lower, "gno") {
		return errors.New("slug must not start with the 'gno' prefix")
	}
	for i := 0; i < len(slug); i++ {
		c := slug[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		isSep := c == '-' || c == '_'
		if !isLower && !isDigit && !isSep {
			return errors.New("slug may only contain lowercase letters, digits, '-' or '_'")
		}
		if i == 0 && isSep {
			return errors.New("slug must start with a letter or digit")
		}
	}
	return nil
}

// ValidatePkgPath checks that a Gno package or realm path follows Onyx conventions
// and avoids path traversal or forbidden "gno"-prefixed leaf names.
func ValidatePkgPath(pkgPath string) error {
	if len(pkgPath) < 12 || len(pkgPath) > 128 {
		return errors.New("package path length must be between 12 and 128 characters")
	}
	if strings.Contains(pkgPath, "..") || strings.Contains(pkgPath, " ") || strings.Contains(pkgPath, "\\") {
		return errors.New("package path contains illegal characters")
	}
	isRealm := strings.HasPrefix(pkgPath, "gno.land/r/")
	isPkg := strings.HasPrefix(pkgPath, "gno.land/p/")
	if !isRealm && !isPkg {
		return errors.New("package path must begin with gno.land/r/ or gno.land/p/")
	}
	parts := strings.Split(pkgPath, "/")
	if len(parts) < 4 {
		return errors.New("package path must include namespace and package name")
	}
	for i := 2; i < len(parts); i++ {
		seg := parts[i]
		if seg == "" {
			return errors.New("package path contains an empty segment")
		}
		for j := 0; j < len(seg); j++ {
			c := seg[j]
			ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_'
			if !ok {
				return errors.New("package path segments must be lowercase alphanumeric or '_'")
			}
		}
	}
	leaf := parts[len(parts)-1]
	if strings.HasPrefix(leaf, "gno") {
		return errors.New("leaf package name must not start with the 'gno' prefix")
	}
	return nil
}

// ValidateStatus ensures the receipt status is one of the allowed lifecycle states.
func ValidateStatus(status string) error {
	switch status {
	case StatusPending, StatusVerified, StatusInert, StatusFailed:
		return nil
	default:
		return errors.New("status must be pending, verified, inert, or failed")
	}
}

// ValidateBlueprint validates all required fields of a Blueprint before storage.
func ValidateBlueprint(bp Blueprint) error {
	if err := ValidateSlug(bp.Slug); err != nil {
		return err
	}
	if len(strings.TrimSpace(bp.Title)) < 3 || len(bp.Title) > 80 {
		return errors.New("title must be between 3 and 80 characters")
	}
	if len(strings.TrimSpace(bp.Category)) < 2 || len(bp.Category) > 32 {
		return errors.New("category must be between 2 and 32 characters")
	}
	if len(strings.TrimSpace(bp.Summary)) < 10 || len(bp.Summary) > 280 {
		return errors.New("summary must be between 10 and 280 characters")
	}
	if err := ValidatePkgPath(bp.PkgPath); err != nil {
		return err
	}
	if !bp.Author.IsValid() {
		return errors.New("invalid author address")
	}
	return nil
}

// ValidateReceipt validates all required fields of a DeploymentReceipt.
func ValidateReceipt(r DeploymentReceipt) error {
	if err := ValidateSlug(r.Slug); err != nil {
		return err
	}
	if err := ValidatePkgPath(r.RealmPath); err != nil {
		return err
	}
	if err := ValidateStatus(r.Status); err != nil {
		return err
	}
	if r.TestsTotal < 0 || r.TestsPassed < 0 || r.TestsPassed > r.TestsTotal {
		return errors.New("invalid test counts: passed must be between 0 and total")
	}
	if len(r.TxHash) > 128 {
		return errors.New("txHash exceeds maximum length")
	}
	if !r.Deployer.IsValid() {
		return errors.New("invalid deployer address")
	}
	return nil
}

// EscapeXML escapes XML special characters for safe SVG text interpolation.
func EscapeXML(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "\"", "&quot;")
	s = strings.ReplaceAll(s, "'", "&apos;")
	return s
}

// EscapeJSON escapes quotes and control characters for minimal JSON serialization.
func EscapeJSON(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, "\"", "\\\"")
	s = strings.ReplaceAll(s, "\n", "\\n")
	s = strings.ReplaceAll(s, "\r", "\\r")
	s = strings.ReplaceAll(s, "\t", "\\t")
	return s
}

// RenderStatusBadgeSVG returns a CSP-safe Markdown image embedding a status badge SVG.
func RenderStatusBadgeSVG(status string, passed, total int) string {
	bg := "#475569"
	label := "PENDING"
	switch status {
	case StatusVerified:
		bg = "#059669"
		label = "VERIFIED"
	case StatusInert:
		bg = "#d97706"
		label = "INERT"
	case StatusFailed:
		bg = "#dc2626"
		label = "FAILED"
	}

	rightText := strconv.Itoa(passed) + "/" + strconv.Itoa(total) + " TESTS"
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="196" height="24" viewBox="0 0 196 24">` +
		`<rect width="88" height="24" rx="4" fill="#0f172a"/>` +
		`<rect x="84" width="112" height="24" rx="4" fill="` + bg + `"/>` +
		`<rect x="84" width="6" height="24" fill="` + bg + `"/>` +
		`<text x="44" y="16" fill="#f8fafc" font-family="monospace" font-size="11" font-weight="bold" text-anchor="middle">` + EscapeXML(label) + `</text>` +
		`<text x="140" y="16" fill="#ffffff" font-family="monospace" font-size="11" font-weight="bold" text-anchor="middle">` + EscapeXML(rightText) + `</text>` +
		`</svg>`

	encoded := base64.StdEncoding.EncodeToString([]byte(svg))
	return "![" + label + " " + rightText + "](data:image/svg+xml;base64," + encoded + ")"
}

// RenderStatsSVG returns a CSP-safe Markdown banner chart summarizing registry health.
func RenderStatsSVG(stats StatsSummary) string {
	bpStr := strconv.Itoa(stats.TotalBlueprints)
	rcStr := strconv.Itoa(stats.TotalReceipts)
	vfStr := strconv.Itoa(stats.VerifiedReceipts)
	inStr := strconv.Itoa(stats.InertReceipts)

	verifyPct := 0
	if stats.TotalReceipts > 0 {
		verifyPct = (stats.VerifiedReceipts * 100) / stats.TotalReceipts
	}
	barWidth := (verifyPct * 220) / 100
	if barWidth < 4 && stats.VerifiedReceipts > 0 {
		barWidth = 4
	}

	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="680" height="128" viewBox="0 0 680 128">` +
		`<rect width="680" height="128" rx="10" fill="#0b1120" stroke="#1e293b" stroke-width="1.5"/>` +
		`<text x="20" y="28" fill="#38bdf8" font-family="monospace" font-size="13" font-weight="bold">REALMWORKBENCH ON-CHAIN TELEMETRY (ONYX-1)</text>` +
		`<rect x="20" y="42" width="145" height="66" rx="6" fill="#111827" stroke="#1e293b"/>` +
		`<text x="32" y="64" fill="#94a3b8" font-family="sans-serif" font-size="11">BLUEPRINTS</text>` +
		`<text x="32" y="92" fill="#f8fafc" font-family="monospace" font-size="24" font-weight="bold">` + bpStr + `</text>` +
		`<rect x="177" y="42" width="145" height="66" rx="6" fill="#111827" stroke="#1e293b"/>` +
		`<text x="189" y="64" fill="#94a3b8" font-family="sans-serif" font-size="11">DEPLOY RECEIPTS</text>` +
		`<text x="189" y="92" fill="#f8fafc" font-family="monospace" font-size="24" font-weight="bold">` + rcStr + `</text>` +
		`<rect x="334" y="42" width="145" height="66" rx="6" fill="#111827" stroke="#1e293b"/>` +
		`<text x="346" y="64" fill="#94a3b8" font-family="sans-serif" font-size="11">VERIFIED / INERT</text>` +
		`<text x="346" y="92" fill="#34d399" font-family="monospace" font-size="22" font-weight="bold">` + vfStr + ` / ` + inStr + `</text>` +
		`<rect x="491" y="42" width="169" height="66" rx="6" fill="#111827" stroke="#1e293b"/>` +
		`<text x="503" y="64" fill="#94a3b8" font-family="sans-serif" font-size="11">VERIFICATION RATE (` + strconv.Itoa(verifyPct) + `%)</text>` +
		`<rect x="503" y="80" width="145" height="12" rx="6" fill="#1e293b"/>` +
		`<rect x="503" y="80" width="` + strconv.Itoa((barWidth*145)/220) + `" height="12" rx="6" fill="#10b981"/>` +
		`</svg>`

	encoded := base64.StdEncoding.EncodeToString([]byte(svg))
	return "![RealmWorkbench Telemetry](data:image/svg+xml;base64," + encoded + ")"
}
