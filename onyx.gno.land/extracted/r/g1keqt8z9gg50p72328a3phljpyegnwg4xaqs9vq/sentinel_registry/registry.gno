package sentinel_registry

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// AuditRecord represents an immutable on-chain security audit entry for a Gno realm.
type AuditRecord struct {
	RealmPath      string
	SourceSHA256   string
	Score          int
	Grade          string
	FindingsHigh   int
	FindingsMedium int
	FindingsLow    int
	Auditor        address
	BlockHeight    int64
	Notes          string
}

var (
	auditHistory = make(map[string][]*AuditRecord)
	latestAudits = make(map[string]*AuditRecord)
	realmOrder   []string
	totalAudits  int
)

// validateAuditInput normalizes and validates audit parameters before state mutation.
func validateAuditInput(
	realmPath string,
	sourceSHA256 string,
	score int,
	grade string,
	highCount int,
	medCount int,
	lowCount int,
) (string, string, string) {
	realmPath = strings.TrimSpace(realmPath)
	if realmPath == "" {
		panic("realmPath cannot be empty")
	}

	sourceSHA256 = strings.ToLower(strings.TrimSpace(sourceSHA256))
	if !isValidSHA256(sourceSHA256) {
		panic("sourceSHA256 must be a 64-character hex string")
	}

	if score < 0 || score > 100 {
		panic("score must be between 0 and 100")
	}

	grade = strings.ToUpper(strings.TrimSpace(grade))
	if !isValidGrade(grade) {
		panic("grade must be one of A, B, C, D, F")
	}

	if highCount < 0 || medCount < 0 || lowCount < 0 {
		panic("finding counts cannot be negative")
	}

	return realmPath, sourceSHA256, grade
}

// PublishAudit records a new security audit result for a target realm.
// Compatible with Gno onyx-1 (`cur realm`, `cur.Previous().Address()`, `chain/runtime`).
func PublishAudit(
	cur realm,
	realmPath string,
	sourceSHA256 string,
	score int,
	grade string,
	highCount int,
	medCount int,
	lowCount int,
	notes string,
) {
	realmPath, sourceSHA256, grade = validateAuditInput(
		realmPath,
		sourceSHA256,
		score,
		grade,
		highCount,
		medCount,
		lowCount,
	)

	auditor := cur.Previous().Address()
	height := runtime.ChainHeight()

	record := &AuditRecord{
		RealmPath:      realmPath,
		SourceSHA256:   sourceSHA256,
		Score:          score,
		Grade:          grade,
		FindingsHigh:   highCount,
		FindingsMedium: medCount,
		FindingsLow:    lowCount,
		Auditor:        auditor,
		BlockHeight:    height,
		Notes:          strings.TrimSpace(notes),
	}

	if _, exists := latestAudits[realmPath]; !exists {
		realmOrder = append(realmOrder, realmPath)
	}

	auditHistory[realmPath] = append(auditHistory[realmPath], record)
	latestAudits[realmPath] = record
	totalAudits++
}

// GetLatestAudit returns a formatted summary of the latest audit for a realmPath.
func GetLatestAudit(realmPath string) (string, bool) {
	realmPath = strings.TrimSpace(realmPath)
	rec, ok := latestAudits[realmPath]
	if !ok || rec == nil {
		return "", false
	}

	var b strings.Builder
	b.WriteString("Realm: ")
	b.WriteString(rec.RealmPath)
	b.WriteString(" | Score: ")
	b.WriteString(strconv.Itoa(rec.Score))
	b.WriteString("/100 (Grade ")
	b.WriteString(rec.Grade)
	b.WriteString(") | Findings (H/M/L): ")
	b.WriteString(strconv.Itoa(rec.FindingsHigh))
	b.WriteByte('/')
	b.WriteString(strconv.Itoa(rec.FindingsMedium))
	b.WriteByte('/')
	b.WriteString(strconv.Itoa(rec.FindingsLow))
	b.WriteString(" | SHA256: ")
	b.WriteString(rec.SourceSHA256)
	b.WriteString(" | Auditor: ")
	b.WriteString(string(rec.Auditor))
	b.WriteString(" | BlockHeight: ")
	b.WriteString(strconv.FormatInt(rec.BlockHeight, 10))
	return b.String(), true
}

// GetAuditCount returns the number of recorded audits for a specific realmPath.
func GetAuditCount(realmPath string) int {
	return len(auditHistory[strings.TrimSpace(realmPath)])
}

// GetTotalAudits returns the total number of audit records stored in the registry.
func GetTotalAudits() int {
	return totalAudits
}

// Render displays the Gno-Sentinel On-Chain Audit Registry UI for gnoweb.
// Avoids panic() and fmt.Sprintf() to ensure deterministic, safe rendering.
func Render(path string) string {
	cleanPath := strings.TrimSpace(strings.TrimPrefix(path, "/"))
	if cleanPath == "" {
		return renderIndex()
	}
	return renderDetail(cleanPath)
}

func renderIndex() string {
	var b strings.Builder
	b.WriteString("# Gno-Sentinel On-Chain Audit Registry\n\n")
	b.WriteString("Immutable security audit attestations for Gno.land realms.\n\n")
	b.WriteString("- **Total Realms Audited:** ")
	b.WriteString(strconv.Itoa(len(realmOrder)))
	b.WriteByte('\n')
	b.WriteString("- **Total Audit Records:** ")
	b.WriteString(strconv.Itoa(totalAudits))
	b.WriteString("\n\n")

	if len(realmOrder) == 0 {
		b.WriteString("_No audits published yet._\n")
		return b.String()
	}

	b.WriteString("| Realm | Score | Grade | Findings (H/M/L) | Source SHA256 | Auditor | Block |\n")
	b.WriteString("| :--- | :---: | :---: | :---: | :--- | :--- | :---: |\n")

	for _, rPath := range realmOrder {
		rec := latestAudits[rPath]
		if rec == nil {
			continue
		}
		b.WriteString("| [")
		b.WriteString(rec.RealmPath)
		b.WriteString("](:")
		b.WriteString(rec.RealmPath)
		b.WriteString(") | ")
		b.WriteString(strconv.Itoa(rec.Score))
		b.WriteString("/100 | **")
		b.WriteString(rec.Grade)
		b.WriteString("** | ")
		b.WriteString(strconv.Itoa(rec.FindingsHigh))
		b.WriteByte('/')
		b.WriteString(strconv.Itoa(rec.FindingsMedium))
		b.WriteByte('/')
		b.WriteString(strconv.Itoa(rec.FindingsLow))
		b.WriteString(" | `")
		b.WriteString(shortHash(rec.SourceSHA256))
		b.WriteString("` | `")
		b.WriteString(string(rec.Auditor))
		b.WriteString("` | ")
		b.WriteString(strconv.FormatInt(rec.BlockHeight, 10))
		b.WriteString(" |\n")
	}

	return b.String()
}

func renderDetail(realmPath string) string {
	records, ok := auditHistory[realmPath]
	if !ok || len(records) == 0 {
		var b strings.Builder
		b.WriteString("# Audit Not Found\n\n")
		b.WriteString("No audit records found for `")
		b.WriteString(realmPath)
		b.WriteString("`.\n\n[Back to Registry](:)\n")
		return b.String()
	}

	var b strings.Builder
	b.WriteString("# Audit History: `")
	b.WriteString(realmPath)
	b.WriteString("`\n\n")
	b.WriteString("[Back to Registry](:)\n\n")
	b.WriteString("- **Total Audits for Realm:** ")
	b.WriteString(strconv.Itoa(len(records)))
	b.WriteString("\n\n")

	// Render newest audit first for quick inspection.
	for i := len(records) - 1; i >= 0; i-- {
		rec := records[i]
		b.WriteString("## Audit #")
		b.WriteString(strconv.Itoa(i + 1))
		b.WriteString("\n\n")
		b.WriteString("- **Score:** ")
		b.WriteString(strconv.Itoa(rec.Score))
		b.WriteString("/100\n")
		b.WriteString("- **Grade:** ")
		b.WriteString(rec.Grade)
		b.WriteByte('\n')
		b.WriteString("- **Findings (High / Medium / Low):** ")
		b.WriteString(strconv.Itoa(rec.FindingsHigh))
		b.WriteString(" / ")
		b.WriteString(strconv.Itoa(rec.FindingsMedium))
		b.WriteString(" / ")
		b.WriteString(strconv.Itoa(rec.FindingsLow))
		b.WriteByte('\n')
		b.WriteString("- **Source SHA256:** `")
		b.WriteString(rec.SourceSHA256)
		b.WriteString("`\n")
		b.WriteString("- **Auditor:** `")
		b.WriteString(string(rec.Auditor))
		b.WriteString("`\n")
		b.WriteString("- **Block Height:** ")
		b.WriteString(strconv.FormatInt(rec.BlockHeight, 10))
		b.WriteByte('\n')
		if rec.Notes != "" {
			b.WriteString("- **Notes:** ")
			b.WriteString(rec.Notes)
			b.WriteByte('\n')
		}
		b.WriteByte('\n')
	}

	return b.String()
}

func shortHash(h string) string {
	if len(h) <= 12 {
		return h
	}
	return h[:12] + "..."
}

func isValidSHA256(s string) bool {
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

func isValidGrade(g string) bool {
	switch g {
	case "A", "B", "C", "D", "F":
		return true
	default:
		return false
	}
}
