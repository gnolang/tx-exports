package realmguard_v2

import (
	"chain"
	"sort"
	"strconv"
	"strings"
	"time"
)

// AuditRecord stores a single automated security/quality scan result for a Gno package or realm.
type AuditRecord struct {
	TargetPath    string
	SourceHash    string
	Score         int
	CriticalCount int
	HighCount     int
	MediumCount   int
	LowCount      int
	Summary       string
	Auditor       address
	Timestamp     int64
}

var (
	latestByPath  = make(map[string]*AuditRecord)
	historyByPath = make(map[string][]*AuditRecord)
	totalAudits   int
)

// SubmitAudit records a new audit attestation for a target Gno realm or package.
func SubmitAudit(
	cur realm,
	targetPath string,
	sourceHash string,
	score int,
	criticalCount int,
	highCount int,
	mediumCount int,
	lowCount int,
	summary string,
) {
	targetPath = strings.TrimSpace(targetPath)
	sourceHash = strings.ToLower(strings.TrimSpace(sourceHash))
	summary = strings.TrimSpace(summary)

	if !isValidTargetPath(targetPath) {
		panic("invalid targetPath: must start with gno.land/r/ or gno.land/p/")
	}
	if !isValidSHA256(sourceHash) {
		panic("invalid sourceHash: must be 64 hex characters")
	}
	if score < 0 || score > 100 {
		panic("invalid score: must be between 0 and 100")
	}
	if criticalCount < 0 || highCount < 0 || mediumCount < 0 || lowCount < 0 {
		panic("invalid finding counts: must be non-negative")
	}
	if len(summary) > 500 {
		panic("summary too long: max 500 characters")
	}

	auditor := cur.Previous().Address()
	rec := &AuditRecord{
		TargetPath:    targetPath,
		SourceHash:    sourceHash,
		Score:         score,
		CriticalCount: criticalCount,
		HighCount:     highCount,
		MediumCount:   mediumCount,
		LowCount:      lowCount,
		Summary:       summary,
		Auditor:       auditor,
		Timestamp:     time.Now().Unix(),
	}

	latestByPath[targetPath] = rec
	historyByPath[targetPath] = append(historyByPath[targetPath], rec)
	totalAudits++

	chain.Emit(
		"AuditSubmitted",
		"target", targetPath,
		"hash", sourceHash,
		"score", strconv.Itoa(score),
		"auditor", auditor.String(),
	)
}

// GetLatestAudit returns the latest audit record as a JSON string for qeval queries.
func GetLatestAudit(targetPath string) string {
	rec, ok := latestByPath[strings.TrimSpace(targetPath)]
	if !ok {
		return ""
	}
	return formatRecordJSON(rec)
}

// GetAuditCount returns the number of recorded audits for a target path.
func GetAuditCount(targetPath string) int {
	history, ok := historyByPath[strings.TrimSpace(targetPath)]
	if !ok {
		return 0
	}
	return len(history)
}

// GetTotalAudits returns the total number of audits submitted to the registry.
func GetTotalAudits() int {
	return totalAudits
}

// IsTrusted returns true if targetPath has a latest audit with criticalCount == 0 and score >= minScore.
// Designed for composable cross-realm security gates.
func IsTrusted(targetPath string, minScore int) bool {
	rec, ok := latestByPath[strings.TrimSpace(targetPath)]
	if !ok {
		return false
	}
	return rec.CriticalCount == 0 && rec.Score >= minScore
}

// VerifySourceHash returns true if targetPath's latest audited SHA-256 matches expectedHash.
func VerifySourceHash(targetPath string, expectedHash string) bool {
	rec, ok := latestByPath[strings.TrimSpace(targetPath)]
	if !ok {
		return false
	}
	return rec.SourceHash == strings.ToLower(strings.TrimSpace(expectedHash))
}

// Render displays the RealmGuard registry overview or a specific realm's audit report.
func Render(path string) string {
	if strings.HasPrefix(path, "?realm=") {
		target := strings.TrimPrefix(path, "?realm=")
		return renderRealmDetail(target)
	}
	if strings.HasPrefix(path, "realm/") {
		target := strings.TrimPrefix(path, "realm/")
		return renderRealmDetail(target)
	}
	return renderHome()
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# RealmGuard Audit Registry\n\n")
	sb.WriteString("Automated security & quality attestations for Gno.land realms and packages.\n\n")
	sb.WriteString("- **Audited Realms:** " + strconv.Itoa(len(latestByPath)) + "\n")
	sb.WriteString("- **Total Submissions:** " + strconv.Itoa(totalAudits) + "\n\n")

	if len(latestByPath) == 0 {
		sb.WriteString("_No audits submitted yet._\n")
		return sb.String()
	}

	keys := make([]string, 0, len(latestByPath))
	for k := range latestByPath {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	sb.WriteString("## Latest Audited Realms\n\n")
	sb.WriteString("| Realm | Status | Score | Findings (C/H/M/L) | Source Hash |\n")
	sb.WriteString("| --- | --- | --- | --- | --- |\n")

	limit := len(keys)
	if limit > 50 {
		limit = 50
	}
	for i := 0; i < limit; i++ {
		rec := latestByPath[keys[i]]
		status := badgeFor(rec.Score, rec.CriticalCount)
		shortHash := rec.SourceHash[:12] + "..."
		sb.WriteString("| [" + rec.TargetPath + "](?realm=" + rec.TargetPath + ") | " +
			status + " | " + strconv.Itoa(rec.Score) + "/100 | " +
			formatCounts(rec) + " | `" + shortHash + "` |\n")
	}

	return sb.String()
}

func renderRealmDetail(targetPath string) string {
	targetPath = strings.TrimSpace(targetPath)
	history, ok := historyByPath[targetPath]
	if !ok || len(history) == 0 {
		return "# RealmGuard: " + targetPath + "\n\n_No audit records found for this path._\n\n[← Back to Registry]()\n"
	}

	latest := history[len(history)-1]

	var sb strings.Builder
	sb.WriteString("# Audit Report: `" + latest.TargetPath + "`\n\n")
	sb.WriteString("- **Status:** " + badgeFor(latest.Score, latest.CriticalCount) + "\n")
	sb.WriteString("- **Latest Score:** " + strconv.Itoa(latest.Score) + "/100\n")
	sb.WriteString("- **Findings:** " +
		strconv.Itoa(latest.CriticalCount) + " Critical, " +
		strconv.Itoa(latest.HighCount) + " High, " +
		strconv.Itoa(latest.MediumCount) + " Medium, " +
		strconv.Itoa(latest.LowCount) + " Low\n")
	sb.WriteString("- **Source SHA-256:** `" + latest.SourceHash + "`\n")
	sb.WriteString("- **Auditor:** `" + latest.Auditor.String() + "`\n")
	sb.WriteString("- **Timestamp:** " + strconv.FormatInt(latest.Timestamp, 10) + "\n")
	if latest.Summary != "" {
		sb.WriteString("- **Summary:** " + latest.Summary + "\n")
	}

	sb.WriteString("\n## Audit History\n\n")
	sb.WriteString("| # | Status | Score | C/H/M/L | Hash | Timestamp |\n")
	sb.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	for i := len(history) - 1; i >= 0; i-- {
		r := history[i]
		sb.WriteString("| " + strconv.Itoa(i+1) + " | " +
			badgeFor(r.Score, r.CriticalCount) + " | " +
			strconv.Itoa(r.Score) + "/100 | " +
			formatCounts(r) + " | `" +
			r.SourceHash[:12] + "...` | " +
			strconv.FormatInt(r.Timestamp, 10) + " |\n")
	}
	sb.WriteString("\n[← Back to Registry]()\n")
	return sb.String()
}

func formatCounts(r *AuditRecord) string {
	return strconv.Itoa(r.CriticalCount) + "/" +
		strconv.Itoa(r.HighCount) + "/" +
		strconv.Itoa(r.MediumCount) + "/" +
		strconv.Itoa(r.LowCount)
}

func badgeFor(score int, criticalCount int) string {
	if criticalCount == 0 && score >= 80 {
		return "PASS"
	}
	if criticalCount == 0 && score >= 50 {
		return "WARN"
	}
	return "FAIL"
}

func formatRecordJSON(r *AuditRecord) string {
	return `{"targetPath":` + strconv.Quote(r.TargetPath) +
		`,"sourceHash":` + strconv.Quote(r.SourceHash) +
		`,"score":` + strconv.Itoa(r.Score) +
		`,"critical":` + strconv.Itoa(r.CriticalCount) +
		`,"high":` + strconv.Itoa(r.HighCount) +
		`,"medium":` + strconv.Itoa(r.MediumCount) +
		`,"low":` + strconv.Itoa(r.LowCount) +
		`,"summary":` + strconv.Quote(r.Summary) +
		`,"auditor":` + strconv.Quote(r.Auditor.String()) +
		`,"timestamp":` + strconv.FormatInt(r.Timestamp, 10) + `}`
}

func isValidTargetPath(p string) bool {
	return strings.HasPrefix(p, "gno.land/r/") || strings.HasPrefix(p, "gno.land/p/")
}

func isValidSHA256(h string) bool {
	if len(h) != 64 {
		return false
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		isDigit := c >= '0' && c <= '9'
		isHex := c >= 'a' && c <= 'f'
		if !isDigit && !isHex {
			return false
		}
	}
	return true
}
